import Foundation
import ImageIO
import UniformTypeIdentifiers
import Darwin

struct StageThreeResult {
    let convertedCount: Int
    let skippedCount: Int
    let peakConcurrentTasks: Int
    let undoRecord: StageThreeUndoRecord?
    init(
        convertedCount: Int,
        skippedCount: Int,
        peakConcurrentTasks: Int = 0,
        undoRecord: StageThreeUndoRecord? = nil
    ) {
        self.convertedCount = convertedCount
        self.skippedCount = skippedCount
        self.peakConcurrentTasks = peakConcurrentTasks
        self.undoRecord = undoRecord
    }
}

enum HEICConverterError: LocalizedError {
    case invalidQuality
    case sourceFileMissing(String)
    case duplicateDestination(String)
    case destinationAlreadyExists(String)
    case cannotOpenSource(String)
    case cannotCreateDestination(String)
    case cannotFinalize(String)
    case cannotWriteOutput(String)
    case cannotWriteRotation(String)
    case cancelled(removedCount: Int)
    case rollbackFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidQuality:
            return "Image quality must be between 1 and 100."
        case .sourceFileMissing(let filename):
            return "Conversion source file not found: \(filename)"
        case .duplicateDestination(let filename):
            return "Multiple shots have the same HEIC/AVIF destination: \(filename)"
        case .destinationAlreadyExists(let filename):
            return "A HEIC/AVIF file with the same name already exists: \(filename)"
        case .cannotOpenSource(let filename):
            return "Cannot open the image: \(filename)"
        case .cannotCreateDestination(let filename):
            return "Cannot create the HEIC/AVIF output file: \(filename)"
        case .cannotFinalize(let filename):
            return "HEIC/AVIF conversion could not be completed: \(filename)"
        case .cannotWriteOutput(let filename):
            return "Cannot save the HEIC/AVIF image to the folder: \(filename)"
        case .cannotWriteRotation(let filename):
            return "Cannot save AVIF rotation metadata: \(filename)"
        case .cancelled(let count):
            return "Conversion cancelled. The \(count) files created in this stage were removed. Renaming and sorting results were kept."
        case .rollbackFailed(let detail):
            return "Conversion stopped, but some generated files could not be removed: \(detail). Renaming and sorting results were kept."
        }
    }
}

struct HEICConverter {
    typealias ProgressHandler = (_ completed: Int, _ total: Int) -> Void

    private struct ConversionItem {
        let inputURL: URL
        let outputURL: URL
        let captureTimestamp: Date
    }

    private let fileManager: FileManager
    private let bundle: Bundle
    private let workerCount: Int

    init(
        fileManager: FileManager = .default,
        bundle: Bundle = .main,
        workerCount: Int = WorkerConcurrency.defaultCount
    ) {
        self.fileManager = fileManager
        self.bundle = bundle
        self.workerCount = WorkerConcurrency.limit(workerCount)
    }

    /// shot당 선택한 고효율 이미지 한 장을 만듭니다.
    /// When convertOnlyJPEG is true, converts only shots containing a JPEG.
    /// When false, converts any eligible still image format (excluding RAW/video
    /// and shots that already contain the target format).
    /// Output always goes into a HEIC/AVIF subfolder inside the working folder.
    func convert(
        stageOneResult: StageOneResult,
        format: EfficientImageFormat,
        quality: Int,
        convertOnlyJPEG: Bool = true,
        cancellationToken: WorkCancellationToken? = nil,
        progress: ProgressHandler? = nil
    ) throws -> StageThreeResult {
        try cancellationToken?.check()
        guard (1...100).contains(quality) else {
            throw HEICConverterError.invalidQuality
        }

        let targetTimeZone = stageOneResult.timeZoneOverrideIdentifier.flatMap {
            CaptureTimeZonePolicy(
                identifier: $0,
                applyDaylightSavingTime: stageOneResult.applyDaylightSavingTime
            )
        }

        let planByMediaID = Dictionary(
            uniqueKeysWithValues: stageOneResult.renamePlan.map {
                ($0.mediaItem.id, $0)
            }
        )

        var conversionItems: [ConversionItem] = []
        conversionItems.reserveCapacity(stageOneResult.shots.count)

        for shot in stageOneResult.shots {
            try cancellationToken?.check()

            guard let selectedItem = shot.conversionCandidate(
                for: format,
                convertOnlyJPEG: convertOnlyJPEG
            ),
                  let renamePlan = planByMediaID[selectedItem.id] else {
                continue
            }

            let inputURL = renamePlan.destinationURL
            let workFolderURL = stageOneResult.workFolderURL
                ?? inputURL.deletingLastPathComponent().deletingLastPathComponent()
            let outputFolderURL = workFolderURL.appendingPathComponent(
                format.folderName,
                isDirectory: true
            )
            let outputURL = outputFolderURL
                .appendingPathComponent(inputURL.lastPathComponent)
                .deletingPathExtension()
                .appendingPathExtension(format.fileExtension)

            conversionItems.append(
                ConversionItem(
                    inputURL: inputURL,
                    outputURL: outputURL,
                    captureTimestamp: Self.resolvedTimestamp(
                        for: selectedItem,
                        targetTimeZone: targetTimeZone
                    )
                )
            )
        }

        try preflight(
            conversionItems,
            cancellationToken: cancellationToken
        )

        let total = conversionItems.count
        progress?(0, total)
        guard !conversionItems.isEmpty else {
            return StageThreeResult(
                convertedCount: 0,
                skippedCount: stageOneResult.shots.count
            )
        }

        let outputDirectories = Set(conversionItems.map {
            $0.outputURL.deletingLastPathComponent()
        })
        var newlyCreatedOutputDirs: [URL] = []
        do {
            for directory in outputDirectories.sorted(by: { $0.path.count < $1.path.count }) {
                if !fileManager.fileExists(atPath: directory.path) {
                    try fileManager.createDirectory(
                        at: directory,
                        withIntermediateDirectories: true
                    )
                    newlyCreatedOutputDirs.append(directory)
                }
            }
        } catch {
            throw HEICConverterError.cannotWriteOutput(format.folderName)
        }

        let state = ConversionState(total: total, progress: progress)

        // Create one shared private staging folder per output directory instead of
        // per-file mkdir/rmdir to avoid APFS directory lock contention on large batches,
        // while still containing any private ImageIO temporary files on rollback.
        var stagingByOutputDir: [String: URL] = [:]
        var createdStagingDirs: [URL] = []
        do {
            for directory in outputDirectories {
                let staging = directory.appendingPathComponent(
                    ".photomuri-convert-\(UUID().uuidString)",
                    isDirectory: true
                )
                guard Darwin.mkdir(staging.path, S_IRWXU) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                stagingByOutputDir[pathKey(directory)] = staging
                createdStagingDirs.append(staging)
                state.record(staging)
            }
        } catch {
            for dir in createdStagingDirs {
                try? fileManager.removeItem(at: dir)
            }
            throw HEICConverterError.cannotWriteOutput(format.folderName)
        }

        let stagingLookup = stagingByOutputDir
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "com.byastra.photomuri.image-workers", qos: .userInitiated, attributes: .concurrent)
        let items = conversionItems
        for _ in 0..<min(workerCount, total) {
            group.enter()
            queue.async {
                defer { group.leave() }
                let worker = HEICConverter(fileManager: FileManager(), bundle: bundle, workerCount: 1)
                // A session must never be shared by concurrent AVIF writers.
                let rotationSession = format == .avif
                    ? ExifToolBundleLocator.locate(in: bundle).map {
                        ExifToolSession(
                            toolURL: $0.executableURL,
                            executableURL: $0.perlExecutableURL,
                            perlLibraryURL: $0.perlLibraryURL
                        )
                    }
                    : nil
                defer { rotationSession?.close() }
                let cancelled = { state.stop.isCancelled || cancellationToken?.isCancelled == true }
                while let index = state.claim(cancelled: cancelled()) {
                    let item = items[index]
                    do {
                        try autoreleasepool {
                            if cancelled() { throw WorkCancellationError.cancelled }
                            let staging = stagingLookup[worker.pathKey(item.outputURL.deletingLastPathComponent())]!
                            let temporary = staging.appendingPathComponent("output-\(index)-\(UUID().uuidString).\(format.fileExtension)")
                            try worker.convertOne(inputURL: item.inputURL, outputURL: temporary,
                                format: format, quality: quality, rotationSession: rotationSession, cancelled: cancelled)
                            if cancelled() { throw WorkCancellationError.cancelled }
                            worker.applyCaptureTimestamp(item.captureTimestamp, to: temporary)
                            // Do not overwrite a destination created since preflight.
                            // Only paths actually published by us enter rollback.
                            try worker.fileManager.moveItem(at: temporary, to: item.outputURL)
                            state.record(item.outputURL, published: true)
                            if cancelled() { throw WorkCancellationError.cancelled }
                            state.finish()
                        }
                    } catch {
                        if error is WorkCancellationError { state.fail(error) }
                        else {
                            let original = error as NSError
                            state.fail(NSError(domain: original.domain, code: original.code, userInfo: [
                                NSLocalizedDescriptionKey: "3/3 \(format.displayName) conversion — \(item.inputURL.lastPathComponent): \(original.localizedDescription) [\(original.domain) code \(original.code)]",
                                NSUnderlyingErrorKey: original, "PhotomuriStage": "3/3 conversion"
                            ]))
                        }
                    }
                }
            }
        }
        // Wait for native encoding, all child writers and session shutdown before
        // deleting outputs. Native ImageIO calls cannot be interrupted midway.
        group.wait()
        let failure = state.error ?? (cancellationToken?.isCancelled == true ? WorkCancellationError.cancelled : nil)
        if let failure {
            var cleanupErrors: [String] = []
            for url in state.artifacts.reversed() where fileManager.fileExists(atPath: url.path) {
                do { try fileManager.removeItem(at: url) }
                catch { cleanupErrors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
            if !cleanupErrors.isEmpty { throw HEICConverterError.rollbackFailed(cleanupErrors.joined(separator: " / ")) }
            if failure is WorkCancellationError { throw HEICConverterError.cancelled(removedCount: state.publishedCount) }
            throw failure
        }

        for dir in createdStagingDirs where fileManager.fileExists(atPath: dir.path) {
            try? fileManager.removeItem(at: dir)
        }

        return StageThreeResult(
            convertedCount: conversionItems.count,
            skippedCount: stageOneResult.shots.count - conversionItems.count,
            peakConcurrentTasks: state.peak,
            undoRecord: StageThreeUndoRecord(
                createdFiles: state.publishedFiles,
                createdDirectories: newlyCreatedOutputDirs
            )
        )
    }

    private func preflight(
        _ items: [ConversionItem],
        cancellationToken: WorkCancellationToken?
    ) throws {
        let grouped = Dictionary(grouping: items) {
            pathKey($0.outputURL)
        }

        if let duplicate = grouped.values.first(where: { $0.count > 1 }) {
            throw HEICConverterError.duplicateDestination(
                duplicate[0].outputURL.lastPathComponent
            )
        }

        for item in items {
            try cancellationToken?.check()
            guard fileManager.fileExists(atPath: item.inputURL.path) else {
                throw HEICConverterError.sourceFileMissing(
                    item.inputURL.lastPathComponent
                )
            }

            if fileManager.fileExists(atPath: item.outputURL.path) {
                throw HEICConverterError.destinationAlreadyExists(
                    item.outputURL.lastPathComponent
                )
            }
        }
    }

    private func convertOne(
        inputURL: URL,
        outputURL: URL,
        format: EfficientImageFormat,
        quality: Int,
        rotationSession: ExifToolSession?,
        cancelled: () -> Bool
    ) throws {
        if cancelled() { throw WorkCancellationError.cancelled }
        let sourceOptions = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(
            inputURL as CFURL,
            sourceOptions
        ) else {
            throw HEICConverterError.cannotOpenSource(
                inputURL.lastPathComponent
            )
        }

        // Encode straight to our unique temporary file rather than retaining a
        // second full compressed-output buffer per concurrent image in memory.
        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            format.typeIdentifier as CFString,
            1,
            nil
        ) else {
            throw HEICConverterError.cannotCreateDestination(
                outputURL.lastPathComponent
            )
        }

        let options = [
            kCGImageDestinationLossyCompressionQuality:
                Double(quality) / 100.0
        ] as CFDictionary

        CGImageDestinationAddImageFromSource(
            destination,
            source,
            0,
            options
        )

        if cancelled() { throw WorkCancellationError.cancelled }
        guard CGImageDestinationFinalize(destination) else {
            throw HEICConverterError.cannotFinalize(
                outputURL.lastPathComponent
            )
        }

        if cancelled() { throw WorkCancellationError.cancelled }

        if format == .avif,
           let rotation = containerRotation(from: source),
           rotation != 0 {
            do {
                try writeAVIFContainerRotation(
                    rotation,
                    to: outputURL,
                    session: rotationSession,
                    cancelled: cancelled
                )
            } catch {
                try? fileManager.removeItem(at: outputURL)
                throw error
            }
        }
    }

    private func containerRotation(
        from source: CGImageSource
    ) -> Int? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(
            source,
            0,
            nil
        ) as? [CFString: Any],
        let value = properties[kCGImagePropertyOrientation] as? NSNumber else {
            return nil
        }

        switch value.intValue {
        case 1: return 0
        case 3: return 180
        case 6: return 90
        case 8: return 270
        default: return nil
        }
    }

    private func writeAVIFContainerRotation(
        _ rotation: Int,
        to outputURL: URL,
        session: ExifToolSession?,
        cancelled: () -> Bool
    ) throws {
        guard let session else {
            throw HEICConverterError.cannotWriteRotation(
                outputURL.lastPathComponent
            )
        }

        let arguments = [
            "-overwrite_original_in_place",
            "-QuickTime:Rotation=\(rotation)",
            outputURL.path
        ]
        let toolTemporary = URL(fileURLWithPath: outputURL.path + "_exiftool_tmp")
        guard !fileManager.fileExists(atPath: toolTemporary.path) else {
            throw HEICConverterError.cannotWriteRotation(toolTemporary.lastPathComponent)
        }
        defer { try? fileManager.removeItem(at: toolTemporary) }
        let result = try session.run(arguments: arguments,
            stage: "3/3 AVIF rotation", filenames: [outputURL.lastPathComponent],
            cancelled: cancelled)
        guard result.status == 0 else {
            let detail = (result.error.isEmpty ? result.output : result.error)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = "3/3 AVIF rotation — \(outputURL.lastPathComponent), ExifTool exit \(result.status): \(detail)"
            throw HEICConverterError.cannotWriteRotation(message)
        }
    }

    private final class ConversionState: @unchecked Sendable {
        private let lock = NSRecursiveLock()
        private let total: Int
        private let progress: ProgressHandler?
        private var next = 0, active = 0, highest = 0, completed = 0, published = 0
        private var urls: [URL] = []
        private var publishedURLs: [URL] = []
        private var failure: Error?
        let stop = WorkCancellationToken()
        init(total: Int, progress: ProgressHandler?) { self.total = total; self.progress = progress }
        func claim(cancelled: Bool) -> Int? {
            lock.lock(); defer { lock.unlock() }
            if cancelled && failure == nil { failure = WorkCancellationError.cancelled; stop.cancel() }
            guard failure == nil, next < total else { return nil }
            defer { next += 1 }
            active += 1; highest = max(highest, active)
            return next
        }
        func record(_ url: URL, published: Bool = false) {
            lock.lock(); defer { lock.unlock() }
            urls.append(url)
            if published {
                self.published += 1
                publishedURLs.append(url)
            }
        }
        func finish() {
            lock.lock(); defer { lock.unlock() }
            active -= 1; completed += 1
            progress?(completed, total)
        }
        func fail(_ error: Error) {
            lock.lock(); defer { lock.unlock() }
            active -= 1
            if failure == nil { failure = error }
            stop.cancel()
        }
        var error: Error? { lock.lock(); defer { lock.unlock() }; return failure }
        var artifacts: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
        var publishedFiles: [URL] { lock.lock(); defer { lock.unlock() }; return publishedURLs }
        var publishedCount: Int { lock.lock(); defer { lock.unlock() }; return published }
        var peak: Int { lock.lock(); defer { lock.unlock() }; return highest }
    }

    private static func resolvedTimestamp(
        for item: MediaItem,
        targetTimeZone: CaptureTimeZonePolicy?
    ) -> Date {
        if let instant = item.captureInstant {
            return instant
        }
        if let targetTimeZone,
           let wallClock = item.captureWallClock,
           let absolute = targetTimeZone.absoluteDate(from: wallClock.dateComponents) {
            return absolute
        }
        return item.captureDate
    }

    private func applyCaptureTimestamp(_ date: Date, to url: URL) {
        do {
            try fileManager.setAttributes(
                [
                    .creationDate: date,
                    .modificationDate: date
                ],
                ofItemAtPath: url.path
            )
        } catch {
            // Non-APFS or network volumes (e.g. SMB/exFAT) may reject birth-time
            // updates; fall back to modificationDate alone without failing conversion.
            try? fileManager.setAttributes(
                [.modificationDate: date],
                ofItemAtPath: url.path
            )
        }
    }

    private func pathKey(_ url: URL) -> String {
        MediaPathKey.normalized(url)
    }
}
