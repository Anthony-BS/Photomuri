import Foundation
import ImageIO
import Darwin

struct StageOneAnalyzer {
    typealias ProgressHandler = (_ completed: Int, _ total: Int) -> Void
    
    private let fileManager: FileManager
    private let calendar: Calendar
    private let bundle: Bundle
    private let applyDaylightSavingTime: Bool
    private var dateParsingCache: DateParsingCache?
    
    init(
        fileManager: FileManager = .default,
        calendar: Calendar = .current,
        bundle: Bundle = .main,
        applyDaylightSavingTime: Bool = true
    ) {
        self.fileManager = fileManager
        self.calendar = calendar
        self.bundle = bundle
        self.applyDaylightSavingTime = applyDaylightSavingTime
    }
    
    /// Stage 1은 파일을 읽고 rename 계획만 계산합니다.
    /// 이 함수는 파일명 변경, 이동, 삭제를 전혀 수행하지 않습니다.
    func analyze(
        folderURL: URL,
        renameTemplate: String,
        timeZoneOverride: TimeZone? = nil,
        renameEnabled: Bool = true,
        preserveOriginals: Bool = false,
        sortIntoSubfolders: Bool = true,
        updateCaptureMetadata: Bool = false,
        captureSnapshot: Bool = true,
        preferFastImageIO: Bool = false,
        workerCount: Int = HardwarePerformanceProfile.detect().fastImageIOAnalysisWorkers,
        exifToolWorkerCount: Int = HardwarePerformanceProfile.detect().exifToolAnalysisWorkers,
        metadataSnapshot: StageOneMetadataSnapshot? = nil,
        cancellationToken: WorkCancellationToken? = nil,
        observer: StageOneAnalysisObserver? = nil,
        progress: ProgressHandler? = nil
    ) throws -> StageOneResult {
        // A separate parser cache for each invocation: safe even when callers
        // invoke the same analyzer value concurrently. No global mutable cache.
        var analyzer = self
        analyzer.dateParsingCache = DateParsingCache()
        return try analyzer.analyzePrepared(folderURL: folderURL, renameTemplate: renameTemplate,
            timeZoneOverride: timeZoneOverride, renameEnabled: renameEnabled, preserveOriginals: preserveOriginals,
            sortIntoSubfolders: sortIntoSubfolders, updateCaptureMetadata: updateCaptureMetadata,
            captureSnapshot: captureSnapshot, preferFastImageIO: preferFastImageIO,
            workerCount: WorkerConcurrency.limit(workerCount),
            exifToolWorkerCount: WorkerConcurrency.limit(exifToolWorkerCount),
            metadataSnapshot: metadataSnapshot, cancellationToken: cancellationToken, observer: observer, progress: progress)
    }

    private func analyzePrepared(
        folderURL: URL, renameTemplate: String, timeZoneOverride: TimeZone?, renameEnabled: Bool,
        preserveOriginals: Bool, sortIntoSubfolders: Bool, updateCaptureMetadata: Bool,
        captureSnapshot: Bool, preferFastImageIO: Bool, workerCount: Int, exifToolWorkerCount: Int,
        metadataSnapshot: StageOneMetadataSnapshot?,
        cancellationToken: WorkCancellationToken?, observer: StageOneAnalysisObserver?, progress: ProgressHandler?
    ) throws -> StageOneResult {
        try cancellationToken?.check()
        observer?.phaseChanged(.checkingFiles)
        let scan = try scanFolder(folderURL)
        let fileURLs = scan.fileURLs
        let needsFingerprints = captureSnapshot || metadataSnapshot != nil
        let before = needsFingerprints ? try fileFingerprints(fileURLs, cancellationToken: cancellationToken) : nil
        let reusable = metadataSnapshot.flatMap { snapshot -> StageOneMetadataSnapshot? in
            guard let before,
                  snapshot.folderPath == folderURL.standardizedFileURL.path,
                  snapshot.bundlePath == bundle.bundleURL.standardizedFileURL.path,
                  snapshot.calendar == calendar,
                  snapshot.filePaths == fileURLs.map(\.path),
                  snapshot.fingerprints == before else { return nil }
            return snapshot
        }
        let total = fileURLs.count
        let progressState = AnalysisProgressReporter(total: total, handler: progress)
        progressState.report(0)

        // Fast ImageIO path when time-zone review/override is disabled and no videos
        // require photo time-zone anchors: reads still image EXIF in parallel via native ImageIO,
        // only invoking ExifTool for RAW files or still images missing ImageIO EXIF dates.
        let hasVideos = fileURLs.contains { mediaKind(for: $0.pathExtension) == .video }
        let canUseFastImageIO = preferFastImageIO
            && reusable == nil
            && timeZoneOverride == nil
            && !captureSnapshot
            && !hasVideos
            && !fileURLs.isEmpty

        if canUseFastImageIO {
            observer?.phaseChanged(.readingMetadata)
            return try analyzeWithFastImageIO(
                folderURL: folderURL,
                scan: scan,
                renameTemplate: renameTemplate,
                renameEnabled: renameEnabled,
                preserveOriginals: preserveOriginals,
                sortIntoSubfolders: sortIntoSubfolders,
                updateCaptureMetadata: updateCaptureMetadata,
                workerCount: workerCount,
                exifToolWorkerCount: exifToolWorkerCount,
                cancellationToken: cancellationToken,
                observer: observer,
                progressState: progressState
            )
        }

        let raw: RawExifToolMetadata
        if let reusable {
            dateParsingCache?.wallClocks = reusable.parsedWallClocks
            dateParsingCache?.invalid = reusable.unparseableDates
            raw = RawExifToolMetadata(records: reusable.records, warnings: reusable.readWarnings,
                                      version: reusable.exifToolVersion)
        } else {
            observer?.phaseChanged(.readingMetadata)
            raw = try readExifToolMetadata(
                for: fileURLs,
                workerCount: exifToolWorkerCount,
                cancellationToken: cancellationToken
            ) { completed in
                progressState.report(min(completed, max(total - 1, 0)))
            }
        }
        observer?.phaseChanged(.planning)
        let metadata = try resolveExifToolMetadata(raw, for: fileURLs, timeZoneOverride: timeZoneOverride,
            cancellationToken: cancellationToken) { completed in
                progressState.report(min(completed, max(total - 1, 0)))
            }
        
        var mediaItems: [MediaItem] = []
        mediaItems.reserveCapacity(fileURLs.count)
        
        for (index, fileURL) in fileURLs.enumerated() {
            try cancellationToken?.check()
            let key = pathKey(fileURL)
            if let item = makeMediaItem(
                from: fileURL,
                exifWallClock: metadata.captureWallClocks[key],
                captureInstant: metadata.captureInstants[key],
                metadataDetails: metadata.detailsByPath[key] ?? "",
                cachedFallback: reusable?.fallbackItems[fileURL.path]
            ) {
                mediaItems.append(item)
            }
            progressState.report(min(index + 1, max(total - 1, 0)))
        }
        
        try cancellationToken?.check()
        
        let shots = makeShots(from: mediaItems)
        let plan = makeRenamePlan(
            shots: shots,
            folderURL: folderURL,
            renameTemplate: renameTemplate,
            renameEnabled: renameEnabled,
            sortIntoSubfolders: sortIntoSubfolders
        )
        let collisions = findCollisions(
            in: plan,
            preserveOriginals: preserveOriginals,
            updateCaptureMetadata: updateCaptureMetadata,
            timeZoneOverride: timeZoneOverride
        )
        try cancellationToken?.check()
        let snapshot: StageOneMetadataSnapshot?
        if needsFingerprints {
            let finalFiles = try scanFolder(folderURL).fileURLs
            let listUnchanged = fileURLs.map(\.path) == finalFiles.map(\.path)
            let after = try fileFingerprints(finalFiles, cancellationToken: cancellationToken)
            if reusable != nil && (!listUnchanged || before != after) {
                // A file changed while recalculating. Never publish a cached plan
                // for it; do a fresh read. This path cannot recurse on cache reuse.
                return try analyze(folderURL: folderURL, renameTemplate: renameTemplate,
                    timeZoneOverride: timeZoneOverride, renameEnabled: renameEnabled,
                    preserveOriginals: preserveOriginals, sortIntoSubfolders: sortIntoSubfolders,
                    updateCaptureMetadata: updateCaptureMetadata, captureSnapshot: captureSnapshot,
                    preferFastImageIO: preferFastImageIO, workerCount: workerCount,
                    cancellationToken: cancellationToken, observer: observer, progress: progress)
            }
            if captureSnapshot, let before, let after, listUnchanged, before == after, raw.cacheable {
                snapshot = reusable ?? StageOneMetadataSnapshot(
                    folderPath: folderURL.standardizedFileURL.path,
                    bundlePath: bundle.bundleURL.standardizedFileURL.path, calendar: calendar,
                    filePaths: fileURLs.map(\.path), fingerprints: after, records: raw.records,
                    readWarnings: raw.warnings, exifToolVersion: raw.version,
                    fallbackItems: Dictionary(uniqueKeysWithValues: mediaItems.filter {
                        metadata.captureWallClocks[pathKey($0.sourceURL)] == nil
                    }.map { ($0.sourceURL.path, $0) }),
                    parsedWallClocks: dateParsingCache?.wallClocks ?? [:], unparseableDates: dateParsingCache?.invalid ?? [])
            } else {
                snapshot = nil
            }
        } else {
            snapshot = nil
        }
        progressState.report(total)
        
        return StageOneResult(
            mediaItems: mediaItems,
            shots: shots,
            renamePlan: plan,
            collisions: collisions,
            timeZoneSummaries: metadata.timeZoneSummaries,
            metadataWarnings: metadata.warnings,
            exifToolVersion: metadata.exifToolVersion,
            timeZoneOverrideIdentifier: timeZoneOverride?.identifier,
            applyDaylightSavingTime: applyDaylightSavingTime,
            metadataSnapshot: snapshot,
            reusedMetadata: reusable != nil,
            workFolderURL: folderURL,
            sortIntoSubfolders: sortIntoSubfolders,
            ignoredFileCount: scan.ignoredCount,
            ignoredExtensions: scan.ignoredExtensions
        )
    }

    private func analyzeWithFastImageIO(
        folderURL: URL,
        scan: FolderScanResult,
        renameTemplate: String,
        renameEnabled: Bool,
        preserveOriginals: Bool,
        sortIntoSubfolders: Bool,
        updateCaptureMetadata: Bool,
        workerCount: Int,
        exifToolWorkerCount: Int,
        cancellationToken: WorkCancellationToken?,
        observer: StageOneAnalysisObserver?,
        progressState: AnalysisProgressReporter
    ) throws -> StageOneResult {
        let fileURLs = scan.fileURLs
        let total = fileURLs.count
        var stillURLs: [URL] = []
        var exifToolURLs: [URL] = []
        stillURLs.reserveCapacity(total)
        for url in fileURLs {
            if let kind = mediaKind(for: url.pathExtension), kind.isStillImage {
                stillURLs.append(url)
            } else {
                exifToolURLs.append(url)
            }
        }

        // Read still-image capture times in parallel via native Apple ImageIO.
        final class FastReadBox: @unchecked Sendable {
            private let lock = NSLock()
            var next = 0
            var completed = 0
            var resolved: [String: (WallClockDateTime, Date?, String)] = [:]
            var fallback: [URL] = []
            func claim(limit: Int) -> Int? {
                lock.lock(); defer { lock.unlock() }
                guard next < limit else { return nil }
                defer { next += 1 }
                return next
            }
            func store(key: String, wallClock: WallClockDateTime, instant: Date?, detail: String,
                       progressState: AnalysisProgressReporter, cap: Int) {
                lock.lock()
                resolved[key] = (wallClock, instant, detail)
                completed += 1
                let count = completed
                lock.unlock()
                progressState.report(min(count, cap))
            }
            func addFallback(_ url: URL) {
                lock.lock(); defer { lock.unlock() }
                fallback.append(url)
            }
        }

        let box = FastReadBox()
        let maxReportBeforeDone = max(total - 1, 0)
        if !stillURLs.isEmpty {
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "com.byastra.photomuri.fast-imageio", qos: .userInitiated, attributes: .concurrent)
            let workers = min(workerCount, stillURLs.count)
            for _ in 0..<workers {
                group.enter()
                queue.async {
                    defer { group.leave() }
                    while let index = box.claim(limit: stillURLs.count) {
                        if cancellationToken?.isCancelled == true { return }
                        autoreleasepool {
                            let url = stillURLs[index]
                            if let (wallClock, instant, detailText) = Self.readImageIOCaptureTime(from: url) {
                                box.store(
                                    key: MediaPathKey.normalized(url),
                                    wallClock: wallClock,
                                    instant: instant,
                                    detail: detailText,
                                    progressState: progressState,
                                    cap: maxReportBeforeDone
                                )
                            } else {
                                box.addFallback(url)
                            }
                        }
                    }
                }
            }
            group.wait()
            try cancellationToken?.check()
        }

        exifToolURLs.append(contentsOf: box.fallback)
        var exifMetadata: ExifToolMetadata?
        if !exifToolURLs.isEmpty {
            let baseCompleted = box.resolved.count
            let raw = try readExifToolMetadata(
                for: exifToolURLs,
                workerCount: exifToolWorkerCount,
                cancellationToken: cancellationToken
            ) { done in
                progressState.report(min(baseCompleted + done, maxReportBeforeDone))
            }
            exifMetadata = try resolveExifToolMetadata(raw, for: exifToolURLs, timeZoneOverride: nil,
                cancellationToken: cancellationToken) { _ in }
        }

        observer?.phaseChanged(.planning)
        var mediaItems: [MediaItem] = []
        mediaItems.reserveCapacity(total)
        for (index, fileURL) in fileURLs.enumerated() {
            try cancellationToken?.check()
            let key = pathKey(fileURL)
            if let (wallClock, instant, detail) = box.resolved[key],
               let kind = mediaKind(for: fileURL.pathExtension) {
                mediaItems.append(MediaItem(
                    sourceURL: fileURL,
                    originalStem: fileURL.deletingPathExtension().lastPathComponent,
                    fileExtension: fileURL.pathExtension,
                    kind: kind,
                    captureDate: wallClock.date(in: calendar),
                    captureWallClock: wallClock,
                    captureDateDetails: "Capture time source: ImageIO (fast)\n\(detail)",
                    captureInstant: instant
                ))
            } else if let item = makeMediaItem(
                from: fileURL,
                exifWallClock: exifMetadata?.captureWallClocks[key],
                captureInstant: exifMetadata?.captureInstants[key],
                metadataDetails: exifMetadata?.detailsByPath[key] ?? ""
            ) {
                mediaItems.append(item)
            }
            progressState.report(min(index + 1, maxReportBeforeDone))
        }

        try cancellationToken?.check()
        let shots = makeShots(from: mediaItems)
        let plan = makeRenamePlan(
            shots: shots,
            folderURL: folderURL,
            renameTemplate: renameTemplate,
            renameEnabled: renameEnabled,
            sortIntoSubfolders: sortIntoSubfolders
        )
        let collisions = findCollisions(
            in: plan,
            preserveOriginals: preserveOriginals,
            updateCaptureMetadata: updateCaptureMetadata,
            timeZoneOverride: nil
        )
        progressState.report(total)
        return StageOneResult(
            mediaItems: mediaItems,
            shots: shots,
            renamePlan: plan,
            collisions: collisions,
            timeZoneSummaries: exifMetadata?.timeZoneSummaries ?? [],
            metadataWarnings: exifMetadata?.warnings ?? [],
            exifToolVersion: exifMetadata?.exifToolVersion,
            timeZoneOverrideIdentifier: nil,
            applyDaylightSavingTime: applyDaylightSavingTime,
            metadataSnapshot: nil,
            reusedMetadata: false,
            workFolderURL: folderURL,
            sortIntoSubfolders: sortIntoSubfolders,
            ignoredFileCount: scan.ignoredCount,
            ignoredExtensions: scan.ignoredExtensions
        )
    }

    private nonisolated static func readImageIOCaptureTime(from url: URL) -> (WallClockDateTime, Date?, String)? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary? else {
            return nil
        }

        let exif = properties[kCGImagePropertyExifDictionary] as? NSDictionary
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? NSDictionary

        func resolveOffset(preferredKeys: [CFString], rawDate: String) -> (Int?, String?) {
            if let exif {
                for key in preferredKeys {
                    if let rawOffset = exif[key] as? String {
                        let trimmed = rawOffset.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let seconds = parseOffsetSeconds(trimmed) {
                            return (seconds, trimmed)
                        }
                    }
                }
            }
            if let suffixSeconds = extractOffsetSuffixSeconds(from: rawDate) {
                return (suffixSeconds, nil)
            }
            return (nil, nil)
        }

        if let exif {
            if let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
               let parsed = WallClockDateTime.parse(original) {
                let (offsetSeconds, offsetText) = resolveOffset(
                    preferredKeys: [
                        kCGImagePropertyExifOffsetTimeOriginal,
                        kCGImagePropertyExifOffsetTimeDigitized,
                        kCGImagePropertyExifOffsetTime
                    ],
                    rawDate: original
                )
                let instant = offsetSeconds.flatMap { parsed.absoluteDate(sourceOffsetSeconds: $0) }
                let detail = offsetText.map { "ImageIO DateTimeOriginal: \(original) (Offset: \($0))" }
                    ?? "ImageIO DateTimeOriginal: \(original)"
                return (parsed, instant, detail)
            }
            if let digitized = exif[kCGImagePropertyExifDateTimeDigitized] as? String,
               let parsed = WallClockDateTime.parse(digitized) {
                let (offsetSeconds, offsetText) = resolveOffset(
                    preferredKeys: [
                        kCGImagePropertyExifOffsetTimeDigitized,
                        kCGImagePropertyExifOffsetTimeOriginal,
                        kCGImagePropertyExifOffsetTime
                    ],
                    rawDate: digitized
                )
                let instant = offsetSeconds.flatMap { parsed.absoluteDate(sourceOffsetSeconds: $0) }
                let detail = offsetText.map { "ImageIO DateTimeDigitized: \(digitized) (Offset: \($0))" }
                    ?? "ImageIO DateTimeDigitized: \(digitized)"
                return (parsed, instant, detail)
            }
        }
        if let tiff,
           let dateTime = tiff[kCGImagePropertyTIFFDateTime] as? String,
           let parsed = WallClockDateTime.parse(dateTime) {
            let (offsetSeconds, offsetText) = resolveOffset(
                preferredKeys: [
                    kCGImagePropertyExifOffsetTime,
                    kCGImagePropertyExifOffsetTimeOriginal
                ],
                rawDate: dateTime
            )
            let instant = offsetSeconds.flatMap { parsed.absoluteDate(sourceOffsetSeconds: $0) }
            let detail = offsetText.map { "ImageIO TIFF DateTime: \(dateTime) (Offset: \($0))" }
                ?? "ImageIO TIFF DateTime: \(dateTime)"
            return (parsed, instant, detail)
        }
        return nil
    }

    private nonisolated static func parseOffsetSeconds(_ value: String) -> Int? {
        if value == "Z" || value == "z" { return 0 }
        let compact = value.replacingOccurrences(of: ":", with: "")
        guard compact.count == 5,
              let signChar = compact.first,
              signChar == "+" || signChar == "-",
              let hours = Int(compact.dropFirst().prefix(2)),
              let minutes = Int(compact.suffix(2)),
              (0...23).contains(hours),
              (0...59).contains(minutes) else {
            return nil
        }
        let sign = signChar == "-" ? -1 : 1
        return sign * ((hours * 60 + minutes) * 60)
    }

    private nonisolated static func extractOffsetSuffixSeconds(from value: String) -> Int? {
        let bytes = Array(value.utf8)
        let n = bytes.count
        guard n >= 1 else { return nil }
        if bytes[n - 1] == 90 { return 0 } // 'Z'
        if n >= 6 && (bytes[n - 6] == 43 || bytes[n - 6] == 45) && bytes[n - 3] == 58 {
            return parseOffsetSeconds(String(decoding: bytes[(n - 6)..<n], as: UTF8.self))
        }
        if n >= 5 && (bytes[n - 5] == 43 || bytes[n - 5] == 45) {
            return parseOffsetSeconds(String(decoding: bytes[(n - 5)..<n], as: UTF8.self))
        }
        return nil
    }
    
    // MARK: - File scan

    /// Fresh stat calls bypass URLResourceValues' cached timestamps. Include
    /// inode/device, size, mtime, ctime, birth time and mode, at nanosecond
    /// resolution. ctime catches a same-size edit with restored mtime.
    /// nil means validation is unavailable: always fall back to a fresh read.
    private func fileFingerprints(_ urls: [URL], cancellationToken: WorkCancellationToken?) throws -> [String: [Int64]]? {
        var stamps: [String: [Int64]] = [:]
        for url in urls {
            try cancellationToken?.check()
            var info = stat()
            guard url.withUnsafeFileSystemRepresentation({ path in
                path.map { Darwin.fstatat(AT_FDCWD, $0, &info, 0) } ?? -1
            }) == 0 else { return nil }
            stamps[url.path] = [Int64(info.st_dev), Int64(bitPattern: info.st_ino), info.st_size,
                Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec),
                Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec),
                Int64(info.st_birthtimespec.tv_sec), Int64(info.st_birthtimespec.tv_nsec), Int64(info.st_mode)]
        }
        return stamps
    }
    
    private struct FolderScanResult {
        let fileURLs: [URL]
        let ignoredCount: Int
        let ignoredExtensions: [String]
    }

    private func scanFolder(_ folderURL: URL) throws -> FolderScanResult {
        var isDirectory: ObjCBool = false
        
        guard fileManager.fileExists(
            atPath: folderURL.path,
            isDirectory: &isDirectory
        ) else {
            throw StageOneAnalyzerError.folderDoesNotExist
        }
        
        guard isDirectory.boolValue else {
            throw StageOneAnalyzerError.selectedURLIsNotFolder
        }
        
        do {
            let keys: Set<URLResourceKey> = [
                .isRegularFileKey,
                .isHiddenKey
            ]
            
            let entries = try fileManager.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )
            var supported: [URL] = []
            var ignoredCount = 0
            var ignoredExts: Set<String> = []
            supported.reserveCapacity(entries.count)

            for url in entries {
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true,
                      values.isHidden != true else {
                    continue
                }
                if mediaKind(for: url.pathExtension) != nil {
                    supported.append(url)
                } else {
                    ignoredCount += 1
                    let ext = url.pathExtension.lowercased()
                    if !ext.isEmpty { ignoredExts.insert(ext.uppercased()) }
                }
            }
            supported.sort {
                $0.lastPathComponent.localizedStandardCompare(
                    $1.lastPathComponent
                ) == .orderedAscending
            }
            return FolderScanResult(
                fileURLs: supported,
                ignoredCount: ignoredCount,
                ignoredExtensions: ignoredExts.sorted()
            )
        } catch {
            throw StageOneAnalyzerError.cannotReadFolder(
                error.localizedDescription
            )
        }
    }
    
    private func makeMediaItem(
        from url: URL,
        exifWallClock: WallClockDateTime?,
        captureInstant: Date?,
        metadataDetails: String,
        cachedFallback: MediaItem? = nil
    ) -> MediaItem? {
        guard let kind = mediaKind(for: url.pathExtension) else {
            return nil
        }
        if exifWallClock == nil, let cachedFallback { return cachedFallback }

        let exifDate = exifWallClock?.date(in: calendar)
        if let exifDate, let exifWallClock {
            return MediaItem(
                sourceURL: url,
                originalStem: url.deletingPathExtension().lastPathComponent,
                fileExtension: url.pathExtension,
                kind: kind,
                captureDate: exifDate,
                captureWallClock: exifWallClock,
                captureDateDetails: "Capture time source: ExifTool\n" + metadataDetails,
                captureInstant: captureInstant
            )
        }

        // ExifTool covers photos, RAW files and videos. ImageIO and file dates
        // remain safe fallbacks when metadata is missing or ExifTool cannot run.
        if kind != .video,
           let (imageWallClock, imageInstant, _) = Self.readImageIOCaptureTime(from: url) {
            return MediaItem(
                sourceURL: url,
                originalStem: url.deletingPathExtension().lastPathComponent,
                fileExtension: url.pathExtension,
                kind: kind,
                captureDate: imageWallClock.date(in: calendar),
                captureWallClock: imageWallClock,
                captureDateDetails: "Capture time source: ImageIO\n" + metadataDetails,
                captureInstant: captureInstant ?? imageInstant
            )
        }

        let values = try? url.resourceValues(forKeys: [
            .creationDateKey,
            .contentModificationDateKey
        ])
        let date = values?.creationDate
            ?? values?.contentModificationDate
            ?? Date(timeIntervalSince1970: 0)
        let sourceLabel = values?.creationDate != nil
            ? "File creation date"
            : values?.contentModificationDate != nil
            ? "File modification date"
            : "No date available (1970 fallback)"

        return MediaItem(
            sourceURL: url,
            originalStem: url.deletingPathExtension().lastPathComponent,
            fileExtension: url.pathExtension,
            kind: kind,
            captureDate: date,
            captureWallClock: WallClockDateTime(from: date, timeZone: calendar.timeZone),
            captureDateDetails: "Capture time source: \(sourceLabel)\n" + metadataDetails,
            captureInstant: captureInstant
        )
    }

    // MARK: - ExifTool metadata

    private func readExifToolMetadata(
        for fileURLs: [URL],
        workerCount: Int = 1,
        cancellationToken: WorkCancellationToken?,
        progress: @escaping (Int) -> Void
    ) throws -> RawExifToolMetadata {
        guard !fileURLs.isEmpty,
              let exifTool = ExifToolBundleLocator.locate(in: bundle, fileManager: fileManager) else {
            return RawExifToolMetadata(
                records: [],
                warnings: exifToolUnavailableWarnings(for: fileURLs),
                version: nil, available: false, cacheable: false
            )
        }
        let executableURL = exifTool.executableURL
        let libraryURL = exifTool.libraryURL
        let perlExecutableURL = exifTool.perlExecutableURL
        let perlLibraryURL = exifTool.perlLibraryURL

        var warnings: [MetadataReadWarning] = []
        var version: String?
        var cacheable = true
        do {
            version = try exifToolVersion(
                executableURL: executableURL,
                libraryURL: libraryURL,
                perlExecutableURL: perlExecutableURL,
                perlLibraryURL: perlLibraryURL,
                cancellationToken: cancellationToken
            )
        } catch {
            if error is WorkCancellationError || cancellationToken?.isCancelled == true {
                throw WorkCancellationError.cancelled
            }
            cacheable = false
            warnings.append(contentsOf: fileURLs.map {
                MetadataReadWarning(sourceURL: $0, message: error.localizedDescription)
            })
        }

        // Keep each Process invocation comfortably below the command-line
        // argument limit. For larger folders (60+ files) on multi-core Apple Silicon,
        // split into balanced chunks and run multiple ExifTool workers in parallel.
        let effectiveWorkers = fileURLs.count >= 60 ? max(workerCount, 1) : 1
        let chunkSize: Int
        if effectiveWorkers > 1 {
            chunkSize = min(200, max(30, (fileURLs.count + effectiveWorkers - 1) / effectiveWorkers))
        } else {
            chunkSize = 200
        }
        let batches = fileURLs.chunked(into: chunkSize)
        let concurrentWorkers = min(effectiveWorkers, batches.count)

        final class ExifBatchState: @unchecked Sendable {
            private let lock = NSLock()
            private var nextIndex = 0
            private var batchProgress: [Int]
            private var results: [([[String: Any]], [MetadataReadWarning], Bool)]
            private var cancelled = false

            init(batchCount: Int) {
                self.batchProgress = Array(repeating: 0, count: batchCount)
                self.results = Array(repeating: ([], [], true), count: batchCount)
            }

            func claim(limit: Int, isCancelled: Bool) -> Int? {
                lock.lock(); defer { lock.unlock() }
                if isCancelled || cancelled {
                    cancelled = true
                    return nil
                }
                guard nextIndex < limit else { return nil }
                defer { nextIndex += 1 }
                return nextIndex
            }

            func updateProgress(batchIndex: Int, completed: Int) -> Int {
                lock.lock(); defer { lock.unlock() }
                if completed > batchProgress[batchIndex] {
                    batchProgress[batchIndex] = completed
                }
                return batchProgress.reduce(0, +)
            }

            func store(batchIndex: Int, records: [[String: Any]], warnings: [MetadataReadWarning], cacheable: Bool) {
                lock.lock(); defer { lock.unlock() }
                results[batchIndex] = (records, warnings, cacheable)
            }

            func markCancelled() {
                lock.lock(); defer { lock.unlock() }
                cancelled = true
            }

            var wasCancelled: Bool {
                lock.lock(); defer { lock.unlock() }
                return cancelled
            }

            var orderedResults: [([[String: Any]], [MetadataReadWarning], Bool)] {
                lock.lock(); defer { lock.unlock() }
                return results
            }
        }

        let commonFlags = [
            executableURL.path,
            "-json",
            "-progress",
            "-a", "-G1:4:5",
            "-charset", "filename=UTF8",
            // Keep native date text. ExifTool's %z invents the Mac's
            // system offset for zone-less camera dates; that is not a
            // recorded camera offset and must not override WorldTime.
            "-Error",
            "-Warning",
            "-Make",
            "-Model",
            "-FileType",
            "-SubSecDateTimeOriginal",
            "-DateTimeOriginal",
            "-OffsetTimeOriginal",
            "-TimeZone",
            "-DaylightSavings",
            "-CreationDate",
            // Avoid Nikon's maker-note CreateDate shadowing the raw
            // QuickTime timestamp in native camera videos.
            "-EXIF:CreateDate",
            "-QuickTime:CreateDate",
            "-MediaCreateDate",
            "-TrackCreateDate"
        ]

        let batchState = ExifBatchState(batchCount: batches.count)
        let runOneBatch: (Int) -> Void = { batchIndex in
            let batch = batches[batchIndex]
            defer {
                let totalDone = batchState.updateProgress(batchIndex: batchIndex, completed: batch.count)
                progress(totalDone)
            }
            let arguments = commonFlags + batch.map(\.path)
            do {
                let result = try ExifToolProcessRunner.run(
                    arguments: arguments,
                    libraryURL: libraryURL,
                    perlLibraryURL: perlLibraryURL,
                    stage: "1/3 metadata analysis",
                    filenames: batch.map(\.lastPathComponent),
                    executableURL: perlExecutableURL,
                    stderrLineHandler: { line in
                        guard let started = Self.exifToolProgressIndex(in: line, batchTotal: batch.count) else { return }
                        // ExifTool reports just before opening the next file.
                        // Its predecessor is complete; do not count the current
                        // file until the next marker or batch exit arrives.
                        let totalDone = batchState.updateProgress(batchIndex: batchIndex, completed: started - 1)
                        progress(totalDone)
                    },
                    cancelled: cancellationToken.map { token in { token.isCancelled } },
                    timeout: 300
                )
                guard result.status == 0 else {
                    let batchWarnings = batch.map {
                        MetadataReadWarning(
                            sourceURL: $0,
                            message: "1/3 metadata analysis — \($0.lastPathComponent): ExifTool exit \(result.status). \(result.error) Using the file date instead."
                        )
                    }
                    batchState.store(batchIndex: batchIndex, records: [], warnings: batchWarnings, cacheable: false)
                    return
                }

                guard let records = try JSONSerialization.jsonObject(
                        with: Data(result.output.utf8)
                      ) as? [[String: Any]] else {
                    let batchWarnings = batch.map {
                        MetadataReadWarning(
                            sourceURL: $0,
                            message: "1/3 metadata analysis — \($0.lastPathComponent): Cannot parse the ExifTool analysis results. Using the file date instead."
                        )
                    }
                    batchState.store(batchIndex: batchIndex, records: [], warnings: batchWarnings, cacheable: false)
                    return
                }

                batchState.store(batchIndex: batchIndex, records: records, warnings: [], cacheable: true)
            } catch {
                if cancellationToken?.isCancelled == true {
                    batchState.markCancelled()
                    return
                }
                // Analysis still continues through ImageIO and file dates.
                let original = error as NSError
                let batchWarnings = batch.map {
                    MetadataReadWarning(
                        sourceURL: $0,
                        message: "1/3 metadata analysis — \($0.lastPathComponent): \(error.localizedDescription) [\(original.domain) code \(original.code)] Using the file date instead."
                    )
                }
                batchState.store(batchIndex: batchIndex, records: [], warnings: batchWarnings, cacheable: false)
            }
        }

        if concurrentWorkers <= 1 {
            for batchIndex in 0..<batches.count {
                try cancellationToken?.check()
                runOneBatch(batchIndex)
                if batchState.wasCancelled {
                    throw WorkCancellationError.cancelled
                }
            }
        } else {
            let group = DispatchGroup()
            let queue = DispatchQueue(
                label: "com.byastra.photomuri.exiftool-analysis",
                qos: .userInitiated,
                attributes: .concurrent
            )
            for _ in 0..<concurrentWorkers {
                group.enter()
                queue.async {
                    defer { group.leave() }
                    while let batchIndex = batchState.claim(
                        limit: batches.count,
                        isCancelled: cancellationToken?.isCancelled == true
                    ) {
                        autoreleasepool {
                            runOneBatch(batchIndex)
                        }
                    }
                }
            }
            group.wait()
            if batchState.wasCancelled || cancellationToken?.isCancelled == true {
                throw WorkCancellationError.cancelled
            }
        }

        try cancellationToken?.check()

        var metadataRecords: [[String: Any]] = []
        metadataRecords.reserveCapacity(fileURLs.count)
        for (batchRecords, batchWarnings, batchCacheable) in batchState.orderedResults {
            if !batchCacheable { cacheable = false }
            warnings.append(contentsOf: batchWarnings)
            metadataRecords.append(contentsOf: batchRecords.map(normalizedMetadataRecord))
        }

        return RawExifToolMetadata(records: metadataRecords, warnings: warnings, version: version, cacheable: cacheable)
    }

    /// Pure tag interpretation uses the SAME rules for fresh and cached reads.
    private func resolveExifToolMetadata(
        _ raw: RawExifToolMetadata, for fileURLs: [URL], timeZoneOverride: TimeZone?,
        cancellationToken: WorkCancellationToken?, progress: (Int) -> Void
    ) throws -> ExifToolMetadata {
        let metadataRecords = raw.records
        guard raw.available else {
            return ExifToolMetadata(captureWallClocks: [:], timeZoneSummaries: unknownTimeZoneSummaries(for: fileURLs),
                warnings: raw.warnings, exifToolVersion: raw.version)
        }
        var warnings = raw.warnings
        var timeZoneAnchors: [TimeZoneAnchor] = []
        for record in metadataRecords {
            try cancellationToken?.check()
            if let anchor = timeZoneAnchor(from: record) { timeZoneAnchors.append(anchor) }
        }
        var wallClocksByPath: [String: WallClockDateTime] = [:]
        var instantsByPath: [String: Date] = [:]
        var recordsByPath: [String: [String: Any]] = [:]
        recordsByPath.reserveCapacity(metadataRecords.count)

        for (index, record) in metadataRecords.enumerated() {
            try cancellationToken?.check()
            defer { progress(index + 1) }
            guard let sourcePath = record["SourceFile"] as? String else {
                continue
            }

            let sourceURL = URL(fileURLWithPath: sourcePath)
            let key = pathKey(sourceURL)
            recordsByPath[key] = record
            guard let kind = mediaKind(for: sourceURL.pathExtension) else {
                continue
            }

            if let errorMessage = record["Error"] as? String {
                warnings.append(
                    metadataWarning(
                        sourceURL: sourceURL,
                        record: record,
                        message: "ExifTool error: \(errorMessage)"
                    )
                )
            } else if let warningMessage = record["Warning"] as? String,
                      isSeriousExifToolWarning(warningMessage) {
                warnings.append(
                    metadataWarning(
                        sourceURL: sourceURL,
                        record: record,
                        message: "ExifTool warning: \(warningMessage)"
                    )
                )
            }

            let wallClock: WallClockDateTime?
            if kind == .video {
                wallClock = videoCaptureWallClock(
                    from: record,
                    sourceURL: sourceURL,
                    timeZoneAnchors: timeZoneAnchors,
                    timeZoneOverride: timeZoneOverride
                )
            } else {
                let metadataValue = metadataDateValue(
                    from: record,
                    kind: kind
                )
                wallClock = adjustedWallClock(
                    metadataValue?.wallClock,
                    sourceOffsetSeconds: metadataOffsetSeconds(from: record),
                    timeZoneOverride: timeZoneOverride
                )
            }

            if let wallClock {
                wallClocksByPath[key] = wallClock
                instantsByPath[key] = metadataCaptureInstant(from: record, kind: kind)
            }
        }

        for fileURL in fileURLs {
            let key = pathKey(fileURL)
            if mediaKind(for: fileURL.pathExtension) == .raw && wallClocksByPath[key] == nil {
                warnings.append(
                    metadataWarning(
                        sourceURL: fileURL,
                        record: recordsByPath[key],
                        message: "RAW capture time was not found. Using the file creation date instead. Check camera support in the latest ExifTool version."
                    )
                )
            }
            if timeZoneOverride != nil && Self.sidecarOnlyMetadataExtensions.contains(fileURL.pathExtension.lowercased()) {
                warnings.append(
                    metadataWarning(
                        sourceURL: fileURL,
                        record: recordsByPath[key],
                        message: "This format does not support direct metadata writes. Time zone changes will be saved in an XMP sidecar file."
                    )
                )
            }
        }

        let summaryKeys = Set(["SubSecDateTimeOriginal", "DateTimeOriginal", "OffsetTimeOriginal", "TimeZone", "DaylightSavings", "CreationDate", "CreateDate", "MediaCreateDate", "TrackCreateDate"])
        return ExifToolMetadata(
            captureWallClocks: wallClocksByPath,
            timeZoneSummaries: makeTimeZoneSummaries(
                fileURLs: fileURLs,
                recordsByPath: recordsByPath
            ),
            warnings: deduplicatedWarnings(warnings),
            exifToolVersion: raw.version,
            detailsByPath: recordsByPath.mapValues { record in
                let kind = (record["SourceFile"] as? String).flatMap {
                    mediaKind(for: URL(fileURLWithPath: $0).pathExtension)
                }
                return record.keys.sorted().filter {
                    summaryKeys.contains(String($0.split(separator: ":").last ?? ""))
                }.compactMap { key in record[key].map { "\(key): \($0)" } }
                    .joined(separator: "\n") + "\nResolved capture offset (seconds): \(metadataOffsetSeconds(from: record, kind: kind).map(String.init) ?? "unknown")"
            },
            captureInstants: instantsByPath
        )
    }

    private static func exifToolProgressIndex(in line: String, batchTotal: Int) -> Int? {
        guard line.hasPrefix("======== "), line.hasSuffix("]"),
              let bracket = line.lastIndex(of: "[") else { return nil }
        let values = line[line.index(after: bracket)..<line.index(before: line.endIndex)]
            .split(separator: "/")
        guard values.count == 2, let index = Int(values[0]), let total = Int(values[1]),
              total == batchTotal, (1...total).contains(index) else { return nil }
        return index
    }

    private func metadataDateValue(
        from record: [String: Any],
        kind: MediaKind? = nil
    ) -> MetadataDateValue? {
        let preferredKeys: [String]

        if kind == .video {
            // A native MOV can contain a camera-clock DateTimeOriginal and a
            // different QuickTime CreateDate. The QuickTime value represents
            // the video timeline; prefer it before maker-note timestamps.
            preferredKeys = [
                "CreationDate",
                "CreateDate",
                "MediaCreateDate",
                "TrackCreateDate",
                "SubSecDateTimeOriginal",
                "DateTimeOriginal"
            ]
        } else {
            preferredKeys = [
                "SubSecDateTimeOriginal",
                "DateTimeOriginal",
                "CreationDate",
                "CreateDate",
                "MediaCreateDate",
                "TrackCreateDate"
            ]
        }

        for key in preferredKeys {
            guard let value = record[key] as? String else { continue }
            if let wallClock = parseMetadataWallClock(value) {
                return MetadataDateValue(wallClock: wallClock, key: key)
            }
        }

        return nil
    }

    private func videoCaptureWallClock(
        from record: [String: Any],
        sourceURL: URL,
        timeZoneAnchors: [TimeZoneAnchor],
        timeZoneOverride: TimeZone?
    ) -> WallClockDateTime? {
        let quickTimeValue = firstMetadataDateValue(
            in: record,
            keys: [
                "CreationDate",
                "CreateDate",
                "MediaCreateDate",
                "TrackCreateDate"
            ]
        )
        let cameraValue = firstMetadataDateValue(
            in: record,
            keys: ["SubSecDateTimeOriginal", "DateTimeOriginal"]
        )

        // Photomuri가 갱신한 영상에는 현지시각과 UTC offset이
        // Keys:CreationDate에 함께 기록됩니다. 이 값이 있으면 오래된
        // 카메라 maker-note보다 우선하여 재작업 시에도 같은 시각을 씁니다.
        if let creationDate = record["CreationDate"] as? String,
           let wallClock = parseMetadataWallClock(creationDate) {
            return adjustedWallClock(
                wallClock,
                sourceOffsetSeconds: timeZoneSuffixSeconds(in: creationDate),
                timeZoneOverride: timeZoneOverride
            )
        }

        if let cameraValue {
            return adjustedWallClock(
                cameraValue.wallClock,
                sourceOffsetSeconds: metadataOffsetSeconds(from: record),
                timeZoneOverride: timeZoneOverride
            )
        }

        guard let quickTimeValue else {
            return nil
        }

        if Self.utcVideoDateKeys.contains(quickTimeValue.key),
           let timeZoneOverride {
            return convertedWallClock(
                quickTimeValue.wallClock,
                sourceOffsetSeconds: 0,
                targetTimeZone: timeZoneOverride
            )
        }

        // A recorded Nikon offset is stronger evidence than neighboring photos.
        // QuickTime's integer timestamp stays UTC; apply the effective camera
        // offset once in DST-free wall-clock arithmetic.
        if Self.utcVideoDateKeys.contains(quickTimeValue.key),
           let offset = metadataOffsetSeconds(from: record, kind: .video) {
            return quickTimeValue.wallClock.addingSeconds(offset)
        }

        // Transcoded videos commonly retain only a timezone-less QuickTime
        // UTC timestamp. Without a user override, recover its local wall-clock
        // from a same-day photo or a consistent anchor within 48 hours.
        if Self.utcVideoDateKeys.contains(quickTimeValue.key),
           let anchor = closestTimeZoneAnchor(
            to: quickTimeValue.wallClock,
            sourceURL: sourceURL,
            among: timeZoneAnchors
           ),
           let offsetSeconds = anchor.offsetSeconds {
            return quickTimeValue.wallClock.addingSeconds(offsetSeconds)
        }

        return quickTimeValue.wallClock
    }

    private func metadataCaptureInstant(from record: [String: Any], kind: MediaKind) -> Date? {
        let localWallClock: WallClockDateTime?
        let offset: Int?
        if kind == .video {
            if let creation = record["CreationDate"] as? String,
               let wallClock = parseMetadataWallClock(creation) {
                localWallClock = wallClock
                offset = timeZoneSuffixSeconds(in: creation)
            } else if let camera = firstMetadataDateValue(
                in: record, keys: ["SubSecDateTimeOriginal", "DateTimeOriginal"]
            ) {
                localWallClock = camera.wallClock
                offset = metadataOffsetSeconds(from: record)
            } else if let quickTime = firstMetadataDateValue(
                in: record, keys: ["CreateDate", "MediaCreateDate", "TrackCreateDate"]
            ), Self.utcVideoDateKeys.contains(quickTime.key) {
                localWallClock = quickTime.wallClock
                offset = 0
            } else {
                return nil
            }
        } else {
            localWallClock = metadataDateValue(from: record, kind: kind)?.wallClock
            offset = metadataOffsetSeconds(from: record)
        }
        guard let localWallClock, let offset else { return nil }
        return localWallClock.absoluteDate(sourceOffsetSeconds: offset)
    }

    private func adjustedWallClock(
        _ local: WallClockDateTime?,
        sourceOffsetSeconds: Int?,
        timeZoneOverride: TimeZone?
    ) -> WallClockDateTime? {
        guard let local else { return nil }
        guard let timeZoneOverride,
              let sourceOffsetSeconds else {
            return local
        }

        return convertedWallClock(
            local,
            sourceOffsetSeconds: sourceOffsetSeconds,
            targetTimeZone: timeZoneOverride
        )
    }

    private func convertedWallClock(
        _ local: WallClockDateTime,
        sourceOffsetSeconds: Int,
        targetTimeZone: TimeZone
    ) -> WallClockDateTime {
        guard let absoluteDate = local.absoluteDate(sourceOffsetSeconds: sourceOffsetSeconds) else {
            return local
        }
        let effectiveZone = CaptureTimeZonePolicy(
            timeZone: targetTimeZone,
            applyDaylightSavingTime: applyDaylightSavingTime
        ).effectiveTimeZone(on: absoluteDate)
        return WallClockDateTime(from: absoluteDate, timeZone: effectiveZone)
    }

    private func firstMetadataDateValue(
        in record: [String: Any],
        keys: [String]
    ) -> MetadataDateValue? {
        for key in keys {
            guard let value = record[key] as? String,
                  let wallClock = parseMetadataWallClock(value) else {
                continue
            }
            return MetadataDateValue(wallClock: wallClock, key: key)
        }

        return nil
    }

    private func timeZoneAnchor(
        from record: [String: Any]
    ) -> TimeZoneAnchor? {
        guard let sourcePath = record["SourceFile"] as? String else {
            return nil
        }

        let sourceURL = URL(fileURLWithPath: sourcePath)
        let kind = mediaKind(for: sourceURL.pathExtension)
        guard kind != .video,
              let wallClock = metadataDateValue(
                from: record,
                kind: kind
              )?.wallClock else {
            return nil
        }

        return TimeZoneAnchor(
            sourceURL: sourceURL,
            wallClock: wallClock,
            utcDate: wallClock.utcDate,
            offsetSeconds: metadataOffsetSeconds(from: record),
            sequence: filenameSequence(in: sourceURL.deletingPathExtension().lastPathComponent)
        )
    }

    private func metadataOffsetSeconds(
        from record: [String: Any],
        kind: MediaKind? = nil
    ) -> Int? {
        if kind == .video,
           let creationDate = record["CreationDate"] as? String,
           let seconds = timeZoneSuffixSeconds(in: creationDate) {
            return seconds
        }

        // EXIF offsets and offsets embedded in date strings already include DST.
        for key in ["OffsetTimeOriginal"] {
            if let explicitOffset = record[key] as? String,
               let seconds = parseTimeZoneOffset(explicitOffset) {
                return seconds
            }
        }

        for key in ["SubSecDateTimeOriginal", "DateTimeOriginal"] {
            if let value = record[key] as? String,
               let seconds = timeZoneSuffixSeconds(in: value) {
                return seconds
            }
        }

        // Family 5 records the metadata path. Keep the WorldTime base offset
        // paired with its own DST flag, not a duplicate NikonTags effective offset.
        let sortedKeys = record.keys.sorted()
        let timeZoneKeys = sortedKeys.filter { $0.hasSuffix(":TimeZone") }
        for key in timeZoneKeys where key.contains("WorldTime") {
            guard let text = record[key] as? String,
                  let base = parseTimeZoneOffset(text) else { continue }
            if let daylight = pairedNikonDaylightSavings(for: key, in: record, sortedKeys: sortedKeys) {
                return base + (nikonDaylightSavings(daylight) ? 3600 : 0)
            }
        }
        // Older metadata records may have a Nikon group without a path.
        for key in timeZoneKeys where key.contains("Nikon") {
            guard let text = record[key] as? String,
                  let offset = parseTimeZoneOffset(text) else { continue }
            if let daylight = pairedNikonDaylightSavings(for: key, in: record, sortedKeys: sortedKeys) {
                return offset + (nikonDaylightSavings(daylight) ? 3600 : 0)
            }
        }
        // NikonTags outside WorldTime can carry an already effective offset.
        // Never attach another group's DST flag to that value.
        for key in timeZoneKeys {
            if let text = record[key] as? String,
               let offset = parseTimeZoneOffset(text) { return offset }
        }
        if let text = record["TimeZone"] as? String,
           let offset = parseTimeZoneOffset(text) {
            let isNikon = (record["Make"] as? String)?.lowercased().contains("nikon") == true
            return offset + (isNikon && nikonDaylightSavings(record["DaylightSavings"]) ? 3600 : 0)
        }

        return nil
    }

    private func nikonDaylightSavings(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.intValue == 1 }
        return ["yes", "on", "1", "true"].contains((value as? String)?.lowercased() ?? "")
    }

    private func pairedNikonDaylightSavings(for offsetKey: String, in record: [String: Any], sortedKeys: [String]) -> Any? {
        func source(_ key: String) -> [String] {
            key.split(separator: ":").dropLast().map(String.init).filter {
                !$0.hasPrefix("Copy")
            }
        }
        let targetSource = source(offsetKey)
        return sortedKeys.first {
            $0.hasSuffix(":DaylightSavings") && source($0) == targetSource
        }.flatMap { record[$0] }
    }

    /// Preserve every grouped tag for source-sensitive offset interpretation,
    /// while supplying deterministic aliases to existing date/camera readers.
    private func normalizedMetadataRecord(_ record: [String: Any]) -> [String: Any] {
        var normalized = record
        let tags = ["SourceFile", "Error", "Warning", "Make", "Model", "FileType",
                    "SubSecDateTimeOriginal", "DateTimeOriginal", "OffsetTimeOriginal",
                    "CreationDate", "CreateDate", "MediaCreateDate", "TrackCreateDate"]
        for tag in tags {
            let keys = record.keys.filter { $0 == tag || $0.hasSuffix(":" + tag) }
                .sorted { left, right in
                    func rank(_ key: String) -> Int {
                        if tag == "CreateDate", key.hasPrefix("QuickTime:") { return 0 }
                        if tag == "CreationDate", key.hasPrefix("Keys:") { return 0 }
                        if key.hasPrefix("ExifIFD:") { return 1 }
                        if key.hasPrefix("Composite:") { return 1 }
                        if key == tag { return 2 }
                        if key.hasPrefix("Nikon:") { return 3 }
                        return 4
                    }
                    let l = rank(left), r = rank(right)
                    return l == r ? left < right : l < r
                }
            if let key = keys.first { normalized[tag] = record[key] }
        }
        return normalized
    }

    private func timeZoneSuffixSeconds(in value: String) -> Int? {
        let bytes = Array(value.utf8)
        let n = bytes.count
        guard n >= 1 else { return nil }
        if bytes[n - 1] == 90 { // 'Z'
            return 0
        }
        if n >= 6 && (bytes[n - 6] == 43 || bytes[n - 6] == 45) && bytes[n - 3] == 58 {
            return parseTimeZoneOffset(String(decoding: bytes[(n - 6)..<n], as: UTF8.self))
        }
        if n >= 5 && (bytes[n - 5] == 43 || bytes[n - 5] == 45) {
            return parseTimeZoneOffset(String(decoding: bytes[(n - 5)..<n], as: UTF8.self))
        }
        return nil
    }

    private func parseTimeZoneOffset(_ value: String) -> Int? {
        let compact = value.replacingOccurrences(of: ":", with: "")
        guard compact.count == 5,
              let signCharacter = compact.first,
              signCharacter == "+" || signCharacter == "-",
              let hours = Int(compact.dropFirst().prefix(2)),
              let minutes = Int(compact.suffix(2)),
              (0...23).contains(hours),
              (0...59).contains(minutes) else {
            return nil
        }

        let sign = signCharacter == "-" ? -1 : 1
        return sign * ((hours * 60 + minutes) * 60)
    }

    private func makeTimeZoneSummaries(
        fileURLs: [URL],
        recordsByPath: [String: [String: Any]]
    ) -> [CaptureTimeZoneSummary] {
        var counts: [String: TimeZoneCount] = [:]

        for fileURL in fileURLs {
            guard let kind = mediaKind(for: fileURL.pathExtension) else {
                continue
            }

            let offsetSeconds = recordsByPath[pathKey(fileURL)].flatMap {
                metadataOffsetSeconds(from: $0, kind: kind)
            }
            let key = offsetSeconds.map(String.init) ?? "unknown"
            var count = counts[key] ?? TimeZoneCount(
                offsetSeconds: offsetSeconds,
                imageCount: 0,
                videoCount: 0
            )

            if kind == .video {
                count.videoCount += 1
            } else {
                count.imageCount += 1
            }
            counts[key] = count
        }

        return counts.values.map {
            CaptureTimeZoneSummary(
                offsetSeconds: $0.offsetSeconds,
                imageCount: $0.imageCount,
                videoCount: $0.videoCount
            )
        }
        .sorted { left, right in
            switch (left.offsetSeconds, right.offsetSeconds) {
            case let (left?, right?):
                return left < right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return false
            }
        }
    }

    private func unknownTimeZoneSummaries(
        for fileURLs: [URL]
    ) -> [CaptureTimeZoneSummary] {
        var imageCount = 0
        var videoCount = 0
        for fileURL in fileURLs {
            guard let kind = mediaKind(for: fileURL.pathExtension) else { continue }
            if kind == .video { videoCount += 1 } else { imageCount += 1 }
        }

        guard imageCount + videoCount > 0 else { return [] }
        return [
            CaptureTimeZoneSummary(
                offsetSeconds: nil,
                imageCount: imageCount,
                videoCount: videoCount
            )
        ]
    }

    private func closestTimeZoneAnchor(
        to videoWallClock: WallClockDateTime,
        sourceURL: URL,
        among anchors: [TimeZoneAnchor]
    ) -> TimeZoneAnchor? {
        let videoUTC = videoWallClock.utcDate
        let usableAnchors = anchors.filter { $0.offsetSeconds != nil }
        let sameDayAnchors = usableAnchors.filter {
            $0.wallClock.year == videoWallClock.year
            && $0.wallClock.month == videoWallClock.month
            && $0.wallClock.day == videoWallClock.day
        }

        if let sameDay = bestAnchor(
            in: sameDayAnchors,
            sourceURL: sourceURL,
            referenceUTC: videoUTC
        ) {
            return sameDay
        }

        guard let closest = bestAnchor(
            in: usableAnchors,
            sourceURL: sourceURL,
            referenceUTC: videoUTC
        ) else {
            return nil
        }

        // A nearby photo is useful for timezone recovery after transcoding,
        // but a week-wide window can accidentally mix separate trips.
        let maximumDistance: TimeInterval = 48 * 60 * 60
        guard abs(closest.utcDate.timeIntervalSince(videoUTC))
                <= maximumDistance else {
            return nil
        }

        return closest
    }

    private func bestAnchor(
        in anchors: [TimeZoneAnchor],
        sourceURL: URL,
        referenceUTC: Date
    ) -> TimeZoneAnchor? {
        guard !anchors.isEmpty else { return nil }

        let sourceStem = sourceURL.deletingPathExtension().lastPathComponent
        let sourceSequence = filenameSequence(in: sourceStem)

        return anchors.min { left, right in
            let leftSequenceDistance = sequenceDistance(sourceSequence, left.sequence)
            let rightSequenceDistance = sequenceDistance(sourceSequence, right.sequence)

            if leftSequenceDistance != rightSequenceDistance {
                return leftSequenceDistance < rightSequenceDistance
            }

            return abs(left.utcDate.timeIntervalSince(referenceUTC))
                < abs(right.utcDate.timeIntervalSince(referenceUTC))
        }
    }

    private func filenameSequence(
        in stem: String
    ) -> FilenameSequence? {
        let chars = Array(stem)
        let end = chars.count
        var start = end
        while start > 0 && chars[start - 1].isASCII && chars[start - 1].isNumber {
            start -= 1
        }
        guard start < end, let number = Int(String(chars[start..<end])) else {
            return nil
        }

        let prefix = MediaPathKey.normalizedStem(String(chars[..<start]))
        return FilenameSequence(prefix: prefix, number: number)
    }

    private func sequenceDistance(
        _ first: FilenameSequence?,
        _ second: FilenameSequence?
    ) -> Int {
        guard let first, let second, first.prefix == second.prefix else {
            return Int.max
        }
        return abs(first.number - second.number)
    }
    
    private func parseMetadataWallClock(_ value: String) -> WallClockDateTime? {
        if let cached = dateParsingCache?.wallClocks[value] { return cached }
        if dateParsingCache?.invalid.contains(value) == true { return nil }
        if let parsed = WallClockDateTime.parse(value) {
            dateParsingCache?.wallClocks[value] = parsed
            return parsed
        }
        dateParsingCache?.invalid.insert(value)
        return nil
    }
    
    private func mediaKind(for fileExtension: String) -> MediaKind? {
        let ext = fileExtension.lowercased()
        if Self.jpegExtensions.contains(ext) { return .jpeg }
        if Self.heicExtensions.contains(ext) { return .heic }
        if Self.avifExtensions.contains(ext) { return .avif }
        if Self.pngExtensions.contains(ext) { return .png }
        if Self.tiffExtensions.contains(ext) { return .tiff }
        if Self.webpExtensions.contains(ext) { return .webp }
        if Self.gifExtensions.contains(ext) { return .gif }
        if Self.jxlExtensions.contains(ext) { return .jxl }
        if Self.bmpExtensions.contains(ext) { return .bmp }
        if Self.rawExtensions.contains(ext) { return .raw }
        if Self.videoExtensions.contains(ext) { return .video }
        return nil
    }
    
    // MARK: - Shot grouping
    
    private func makeShots(from items: [MediaItem]) -> [MediaShot] {
        let groups = Dictionary(grouping: items) {
            MediaPathKey.normalizedStem($0.originalStem)
        }
        
        let sortedGroups = groups.values.sorted { left, right in
            let leftWall = left.compactMap(\.captureWallClock).min()
            let rightWall = right.compactMap(\.captureWallClock).min()
            if let leftWall, let rightWall, leftWall != rightWall {
                return leftWall < rightWall
            }
            let leftDate = left.map(\.captureDate).min() ?? .distantPast
            let rightDate = right.map(\.captureDate).min() ?? .distantPast
            
            if leftDate != rightDate {
                return leftDate < rightDate
            }
            
            let leftName = left.first?.originalStem ?? ""
            let rightName = right.first?.originalStem ?? ""
            return leftName.localizedStandardCompare(rightName) == .orderedAscending
        }
        
        return sortedGroups.enumerated().map { offset, group in
            let sortedItems = group.sorted {
                $0.sourceURL.lastPathComponent.localizedStandardCompare(
                    $1.sourceURL.lastPathComponent
                ) == .orderedAscending
            }
            let stem = sortedItems.first?.originalStem ?? ""
            let earliestWall = sortedItems.compactMap(\.captureWallClock).min()
            let earliestDate = sortedItems.map(\.captureDate).min() ?? .distantPast
            
            return MediaShot(
                id: MediaPathKey.normalizedStem(stem),
                originalStem: stem,
                captureDate: earliestDate,
                captureWallClock: earliestWall,
                sequenceIndex: offset + 1,
                items: sortedItems
            )
        }
    }
    
    // MARK: - Rename plan
    
    private func makeRenamePlan(
        shots: [MediaShot],
        folderURL: URL,
        renameTemplate: String,
        renameEnabled: Bool,
        sortIntoSubfolders: Bool
    ) -> [RenamePlanItem] {
        shots.flatMap { shot in
            shot.items.map { item in
                let shouldRename = renameEnabled
                && !hasDatePrefix(item.originalStem)
                let destinationFolder = sortIntoSubfolders
                ? folderURL.appendingPathComponent(
                    item.kind.classificationFolderName,
                    isDirectory: true
                )
                : folderURL
                let destinationFilename: String
                if shouldRename {
                    if let wall = shot.captureWallClock {
                        destinationFilename = RenameTemplateParser.render(
                            template: renameTemplate,
                            year: wall.year,
                            month: wall.month,
                            day: wall.day,
                            hour: wall.hour,
                            minute: wall.minute,
                            second: wall.second,
                            originalStem: item.originalStem,
                            sequenceIndex: shot.sequenceIndex,
                            fileExtension: item.fileExtension
                        )
                    } else {
                        destinationFilename = RenameTemplateParser.render(
                            template: renameTemplate,
                            date: shot.captureDate,
                            originalStem: item.originalStem,
                            sequenceIndex: shot.sequenceIndex,
                            fileExtension: item.fileExtension,
                            calendar: calendar
                        )
                    }
                } else {
                    destinationFilename = item.sourceURL.lastPathComponent
                }
                let destinationURL = destinationFolder.appendingPathComponent(
                    destinationFilename
                )
                
                return RenamePlanItem(
                    mediaItem: item,
                    shotID: shot.id,
                    sequenceIndex: shot.sequenceIndex,
                    destinationURL: destinationURL,
                    shouldRename: shouldRename
                )
            }
        }
    }
    
    /// stem의 시작이 유효한 YYMMDD 또는 YYYYMMDD 날짜(적절한 경계 포함)이면 rename을 건너뜁니다.
    /// 유닉스 타임스탬프(예: 1705012345)나 9~10자리 숫자 ID의 오탐을 방지합니다.
    private func hasDatePrefix(_ stem: String) -> Bool {
        let digits = String(stem.prefix { $0.isASCII && $0.isNumber })
        let count = digits.count

        if count == 8 || (count == 14 && isValidTimeDigits(String(digits.dropFirst(8)))) {
            if isValidDatePrefix(String(digits.prefix(8)), fourDigitYear: true) {
                return true
            }
        }

        if count == 6 || (count == 12 && isValidTimeDigits(String(digits.dropFirst(6)))) {
            if isValidDatePrefix(String(digits.prefix(6)), fourDigitYear: false) {
                return true
            }
        }

        return false
    }

    private func isValidTimeDigits(_ value: String) -> Bool {
        let chars = Array(value)
        guard chars.count == 6,
              let hh = Int(String(chars[0..<2])),
              let mm = Int(String(chars[2..<4])),
              let ss = Int(String(chars[4..<6])) else {
            return false
        }
        return (0...23).contains(hh) && (0...59).contains(mm) && (0...59).contains(ss)
    }
    
    private func isValidDatePrefix(
        _ value: String,
        fourDigitYear: Bool
    ) -> Bool {
        let yearLength = fourDigitYear ? 4 : 2
        let expectedLength = yearLength + 4
        guard value.count == expectedLength else { return false }
        
        let characters = Array(value)
        let yearText = String(characters[0..<yearLength])
        let monthText = String(characters[yearLength..<(yearLength + 2)])
        let dayText = String(characters[(yearLength + 2)..<expectedLength])
        
        guard let parsedYear = Int(yearText),
              let month = Int(monthText),
              let day = Int(dayText) else {
            return false
        }
        
        let year = fourDigitYear ? parsedYear : 2000 + parsedYear
        guard (1970...2099).contains(year), (1...12).contains(month), day >= 1 else {
            return false
        }
        let maxDay: Int
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
        case 4, 6, 9, 11: maxDay = 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = leap ? 29 : 28
        default: maxDay = 0
        }
        return day <= maxDay
    }
    
    // MARK: - Collision check
    
    private func findCollisions(
        in plan: [RenamePlanItem],
        preserveOriginals: Bool,
        updateCaptureMetadata: Bool,
        timeZoneOverride: TimeZone?
    ) -> [RenameCollision] {
        let groupedByDestination = Dictionary(grouping: plan) {
            pathKey($0.destinationURL)
        }
        var collisions: [RenameCollision] = []
        
        for group in groupedByDestination.values where group.count > 1 {
            collisions.append(
                RenameCollision(
                    destinationURL: group[0].destinationURL,
                    sourceURLs: group.map { $0.mediaItem.sourceURL },
                    reason: "Multiple files have the same final filename."
                )
            )
        }
        
        let duplicatedKeys = Set(
            groupedByDestination.compactMap { key, value in
                value.count > 1 ? key : nil
            }
        )
        let itemsToClassify = plan.filter {
            pathKey($0.mediaItem.sourceURL) != pathKey($0.destinationURL)
        }
        let vacatedSourceKeys: Set<String> = preserveOriginals
        ? []
        : Set(
            itemsToClassify.map {
                pathKey($0.mediaItem.sourceURL)
            }
        )
        
        for item in itemsToClassify {
            let destinationKey = pathKey(item.destinationURL)
            guard !duplicatedKeys.contains(destinationKey) else { continue }
            
            if fileManager.fileExists(atPath: item.destinationURL.path),
               !vacatedSourceKeys.contains(destinationKey) {
                collisions.append(
                    RenameCollision(
                        destinationURL: item.destinationURL,
                        sourceURLs: [item.mediaItem.sourceURL],
                        reason: "A file with the same name already exists at the destination."
                    )
                )
            }
        }

        if preserveOriginals && updateCaptureMetadata && timeZoneOverride != nil {
            for item in plan where pathKey(item.mediaItem.sourceURL) == pathKey(item.destinationURL) {
                let destinationKey = pathKey(item.destinationURL)
                guard !duplicatedKeys.contains(destinationKey) else { continue }
                collisions.append(
                    RenameCollision(
                        destinationURL: item.destinationURL,
                        sourceURLs: [item.mediaItem.sourceURL],
                        reason: "Cannot update metadata at the original path while Preserve Originals is enabled. Enable Sort into Subfolders by Format or Rename Files."
                    )
                )
            }
        }
        
        return collisions.sorted {
            $0.destinationURL.path.localizedStandardCompare(
                $1.destinationURL.path
            ) == .orderedAscending
        }
    }
    
    private func pathKey(_ url: URL) -> String {
        MediaPathKey.normalized(url)
    }

    private func exifToolVersion(
        executableURL: URL,
        libraryURL: URL,
        perlExecutableURL: URL,
        perlLibraryURL: URL?,
        cancellationToken: WorkCancellationToken?
    ) throws -> String? {
        let result = try ExifToolProcessRunner.run(arguments: [executableURL.path, "-ver"],
            libraryURL: libraryURL, perlLibraryURL: perlLibraryURL,
            stage: "1/3 ExifTool version query", filenames: [executableURL.lastPathComponent],
            executableURL: perlExecutableURL,
            cancelled: cancellationToken.map { token in { token.isCancelled } },
            timeout: 30)
        guard result.status == 0 else {
            throw NSError(domain: "Photomuri.ExifToolExit", code: Int(result.status), userInfo: [
                NSLocalizedDescriptionKey: "1/3 ExifTool version query — \(executableURL.lastPathComponent): exit \(result.status). \(result.error)"
            ])
        }
        let version = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    private func exifToolUnavailableWarnings(
        for fileURLs: [URL]
    ) -> [MetadataReadWarning] {
        fileURLs.compactMap { fileURL in
            guard mediaKind(for: fileURL.pathExtension) == .raw else {
                return nil
            }
            return MetadataReadWarning(
                sourceURL: fileURL,
                message: "RAW metadata could not be checked because the bundled ExifTool is unavailable."
            )
        }
    }

    private func metadataWarning(
        sourceURL: URL,
        record: [String: Any]?,
        message: String
    ) -> MetadataReadWarning {
        let make = (record?["Make"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (record?["Model"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cameraName = [make, model]
            .compactMap { value in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            .joined(separator: " ")

        return MetadataReadWarning(
            sourceURL: sourceURL,
            cameraName: cameraName.isEmpty ? nil : cameraName,
            message: message
        )
    }

    private func isSeriousExifToolWarning(_ message: String) -> Bool {
        let normalized = message.lowercased()
        return ["unsupported", "error", "corrupt", "invalid"]
            .contains { normalized.contains($0) }
    }

    private func deduplicatedWarnings(
        _ warnings: [MetadataReadWarning]
    ) -> [MetadataReadWarning] {
        var seen: Set<String> = []
        return warnings.filter { warning in
            let key = pathKey(warning.sourceURL) + "|" + warning.message
            return seen.insert(key).inserted
        }
    }

    private struct MetadataDateValue {
        let wallClock: WallClockDateTime
        let key: String
    }

    private final class DateParsingCache {
        var wallClocks: [String: WallClockDateTime] = [:]
        var invalid: Set<String> = []
    }

    private struct RawExifToolMetadata {
        let records: [[String: Any]]
        let warnings: [MetadataReadWarning]
        let version: String?
        var available = true
        var cacheable = true
    }

    private struct ExifToolMetadata {
        let captureWallClocks: [String: WallClockDateTime]
        let timeZoneSummaries: [CaptureTimeZoneSummary]
        let warnings: [MetadataReadWarning]
        let exifToolVersion: String?
        var detailsByPath: [String: String] = [:]
        var captureInstants: [String: Date] = [:]
    }

    private struct TimeZoneCount {
        let offsetSeconds: Int?
        var imageCount: Int
        var videoCount: Int
    }

    private struct TimeZoneAnchor {
        let sourceURL: URL
        let wallClock: WallClockDateTime
        let utcDate: Date
        let offsetSeconds: Int?
        let sequence: FilenameSequence?
    }

    private struct FilenameSequence {
        let prefix: String
        let number: Int
    }

    private static let utcVideoDateKeys: Set<String> = [
        "CreateDate", "MediaCreateDate", "TrackCreateDate"
    ]

    private static let jpegExtensions: Set<String> = [
        "jpg", "jpeg", "jpe"
    ]

    private static let heicExtensions: Set<String> = [
        "heic", "heif", "hif"
    ]

    private static let avifExtensions: Set<String> = [
        "avif"
    ]

    private static let pngExtensions: Set<String> = [
        "png"
    ]

    private static let tiffExtensions: Set<String> = [
        "tif", "tiff"
    ]

    private static let webpExtensions: Set<String> = [
        "webp"
    ]

    private static let gifExtensions: Set<String> = [
        "gif"
    ]

    private static let jxlExtensions: Set<String> = [
        "jxl"
    ]

    private static let bmpExtensions: Set<String> = [
        "bmp"
    ]
    
    private static let rawExtensions: Set<String> = [
        "3fr", "arw", "cr2", "cr3", "dng", "erf", "fff", "iiq",
        "kdc", "mef", "mos", "mrw", "nef", "nrw", "orf", "pef",
        "raf", "raw", "rw2", "rwl", "sr2", "srf", "srw", "x3f"
    ]
    
    private static let videoExtensions: Set<String> = [
        "avi", "m4v", "mkv", "mov", "mp4", "mts", "m2ts", "webm"
    ]

    /// Read/classify support exists, but ExifTool 13.59 does not write these
    /// containers directly. Stage 2 stores requested metadata in XMP instead.
    private static let sidecarOnlyMetadataExtensions: Set<String> = [
        "bmp",
        "3fr", "kdc", "srf",
        "avi", "mkv", "mts", "m2ts", "webm"
    ]
}

/// Metadata reading and plan assembly share one file counter. Never move it
/// backwards when the cached records are later converted into MediaItems.
private final class AnalysisProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int
    private let handler: StageOneAnalyzer.ProgressHandler?
    private var completed = -1

    init(total: Int, handler: StageOneAnalyzer.ProgressHandler?) {
        self.total = max(total, 0)
        self.handler = handler
    }

    func report(_ value: Int) {
        lock.lock()
        let next = min(max(value, 0), total)
        guard next > completed else { lock.unlock(); return }
        completed = next
        lock.unlock()
        handler?(next, total)
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [] }

        return stride(from: 0, to: count, by: size).map { start in
            Array(self[start..<Swift.min(start + size, count)])
        }
    }
}
