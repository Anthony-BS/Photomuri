import Foundation
import ImageIO
import CoreGraphics

@main
struct WorkRestoreTests {
    static let fm = FileManager.default

    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func writeJPEG(
        to url: URL,
        dateTimeOriginal: String,
        offset: String = "+09:00",
        color: (CGFloat, CGFloat, CGFloat) = (0.2, 0.5, 0.8)
    ) throws {
        let context = CGContext(
            data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            fatalError("Cannot create JPEG destination")
        }
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal,
                kCGImagePropertyExifOffsetTimeOriginal: offset
            ]
        ]
        CGImageDestinationAddImage(dest, context.makeImage()!, props as CFDictionary)
        check(CGImageDestinationFinalize(dest), "Finalize \(url.lastPathComponent)")
    }

    static func main() throws {
        let bundle = Bundle(path: CommandLine.arguments[1])!
        let root = fm.temporaryDirectory.appendingPathComponent("Photomuri-Restore-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Preserve Originals ON + Sort ON + HEIC Conversion -> Restore
        do {
            let folder = root.appendingPathComponent("case1-preserve-on")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let origURL = folder.appendingPathComponent("photo.JPG")
            try writeJPEG(to: origURL, dateTimeOriginal: "2026:07:01 10:00:00")
            let origBytes = try Data(contentsOf: origURL)

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                renameEnabled: true,
                preserveOriginals: true,
                sortIntoSubfolders: true
            )
            let s2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis,
                preserveOriginals: true,
                updateCaptureMetadata: false,
                retainRestoreBackup: true
            )
            let s3 = try HEICConverter(bundle: bundle).convert(
                stageOneResult: analysis,
                format: .heic,
                quality: 85
            )
            let session = WorkRestoreSession(stageTwo: s2.undoRecord, stageThree: s3.undoRecord)
            check(session.hasRestorableChanges, "Case 1 must be restorable")
            check(!session.hasBackupFiles, "Case 1 (Preserve ON) must not create backup directory")

            let restored = try session.restore()
            check(restored.removedFileCount == 2, "Expected 2 generated files removed, got \(restored.removedFileCount)")
            check(restored.removedDirectoryCount == 2, "Expected 2 newly created folders removed, got \(restored.removedDirectoryCount)")
            check(fm.fileExists(atPath: origURL.path), "Original file must remain")
            check(try Data(contentsOf: origURL) == origBytes, "Original bytes unchanged")
            check(!fm.fileExists(atPath: folder.appendingPathComponent("JPG").path), "Newly created JPG/ must be removed")
            check(!fm.fileExists(atPath: folder.appendingPathComponent("HEIC").path), "Newly created HEIC/ must be removed")
            print("PASS: Case 1 - Preserve Originals ON + Sort ON + HEIC Restore")
        }

        // 2. Simple Rename + Sort ON + Pre-existing JPG/ preserved + .DS_Store inside newly created HEIC/
        do {
            let folder = root.appendingPathComponent("case2-move-and-preexisting")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let preexistingJPG = folder.appendingPathComponent("JPG", isDirectory: true)
            try fm.createDirectory(at: preexistingJPG, withIntermediateDirectories: true)
            let keepFile = preexistingJPG.appendingPathComponent("keep_me.txt")
            try Data("preexisting".utf8).write(to: keepFile)

            let origURL = folder.appendingPathComponent("trip.JPG")
            try writeJPEG(to: origURL, dateTimeOriginal: "2026:07:02 11:22:33")
            let origBytes = try Data(contentsOf: origURL)

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                renameEnabled: true,
                preserveOriginals: false,
                sortIntoSubfolders: true
            )
            let s2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis,
                preserveOriginals: false,
                updateCaptureMetadata: false,
                retainRestoreBackup: true
            )
            let s3 = try HEICConverter(bundle: bundle).convert(
                stageOneResult: analysis,
                format: .heic,
                quality: 85
            )
            // Simulate Finder creating .DS_Store when user inspects HEIC/ before clicking Restore
            let dsStore = folder.appendingPathComponent("HEIC/.DS_Store")
            try Data([0, 0, 0, 1]).write(to: dsStore)

            let session = WorkRestoreSession(stageTwo: s2.undoRecord, stageThree: s3.undoRecord)
            let restored = try session.restore()
            check(restored.restoredFileCount == 1 && restored.removedFileCount == 1, "Restored 1 moved file and removed 1 HEIC")
            let restoredTripBytes = try Data(contentsOf: origURL)
            check(fm.fileExists(atPath: origURL.path) && restoredTripBytes == origBytes, "Original trip.JPG restored")
            check(!fm.fileExists(atPath: folder.appendingPathComponent("HEIC").path), "Newly created HEIC/ with only .DS_Store removed")
            check(fm.fileExists(atPath: preexistingJPG.path) && fm.fileExists(atPath: keepFile.path), "Pre-existing JPG/ and keep_me.txt preserved")
            print("PASS: Case 2 - Move + HEIC Restore preserves pre-existing folder and cleans .DS_Store folder")
        }

        // 3. Cyclic / overlapping in-place rename (a.JPG <-> b.JPG)
        do {
            let folder = root.appendingPathComponent("case3-cyclic-swap")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let urlA = folder.appendingPathComponent("001.JPG")
            let urlB = folder.appendingPathComponent("002.JPG")
            // Give 002.JPG an earlier timestamp than 001.JPG so sequence [s3] swaps 001 <-> 002!
            try writeJPEG(to: urlA, dateTimeOriginal: "2026:07:03 10:00:02", color: (1, 0, 0))
            try writeJPEG(to: urlB, dateTimeOriginal: "2026:07:03 10:00:01", color: (0, 0, 1))
            let bytesA = try Data(contentsOf: urlA)
            let bytesB = try Data(contentsOf: urlB)

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "[s3]",
                renameEnabled: true,
                preserveOriginals: false,
                sortIntoSubfolders: false
            )
            let s2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis,
                preserveOriginals: false,
                updateCaptureMetadata: false,
                retainRestoreBackup: true
            )
            // After swap, 001.JPG holds bytesB and 002.JPG holds bytesA
            let swappedA = try Data(contentsOf: urlA)
            let swappedB = try Data(contentsOf: urlB)
            check(swappedA == bytesB && swappedB == bytesA, "Cyclic swap executed")

            let session = WorkRestoreSession(stageTwo: s2.undoRecord)
            _ = try session.restore()
            let restoredA = try Data(contentsOf: urlA)
            let restoredB = try Data(contentsOf: urlB)
            check(restoredA == bytesA && restoredB == bytesB, "Cyclic swap restored cleanly")
            print("PASS: Case 3 - Cyclic overlapping rename restored without collision")
        }

        // 4. TimeZone Metadata Update ON + Preserve OFF (direct JPG + sidecar MKV) + HEIC -> Restore
        do {
            let folder = root.appendingPathComponent("case4-metadata-restore")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let jpgURL = folder.appendingPathComponent("seoul.JPG")
            let mkvURL = folder.appendingPathComponent("clip.MKV")
            try writeJPEG(to: jpgURL, dateTimeOriginal: "2026:07:04 12:00:00", offset: "+09:00")
            let origJPGBytes = try Data(contentsOf: jpgURL)
            let origMKVBytes = Data("synthetic-mkv-bytes".utf8)
            try origMKVBytes.write(to: mkvURL)

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                timeZoneOverride: TimeZone(identifier: "Europe/London")!,
                renameEnabled: true,
                preserveOriginals: false,
                sortIntoSubfolders: true,
                updateCaptureMetadata: true
            )
            let s2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis,
                preserveOriginals: false,
                updateCaptureMetadata: true,
                retainRestoreBackup: true
            )
            let s3 = try HEICConverter(bundle: bundle).convert(
                stageOneResult: analysis,
                format: .heic,
                quality: 85
            )
            let session = WorkRestoreSession(stageTwo: s2.undoRecord, stageThree: s3.undoRecord)
            check(session.hasBackupFiles, "Metadata update + Preserve OFF must retain temporary backup dir")
            let backupDir = s2.undoRecord!.backupDirectory!
            check(fm.fileExists(atPath: backupDir.path), "Backup dir exists while popup open")

            // Verify modified JPG actually changed bytes before restore
            let destJPG = analysis.renamePlan.first { $0.mediaItem.kind == .jpeg }!.destinationURL
            check(try Data(contentsOf: destJPG) != origJPGBytes, "Modified JPG bytes differ from original")

            _ = try session.restore()
            check(!fm.fileExists(atPath: backupDir.path), "Backup dir removed after restore")
            let restoredJPGBytes = try Data(contentsOf: jpgURL)
            let restoredMKVBytes = try Data(contentsOf: mkvURL)
            check(fm.fileExists(atPath: jpgURL.path) && restoredJPGBytes == origJPGBytes, "Untouched original JPG restored byte-for-byte")
            check(fm.fileExists(atPath: mkvURL.path) && restoredMKVBytes == origMKVBytes, "Original MKV restored")
            let remaining = try fm.contentsOfDirectory(atPath: folder.path).sorted()
            check(remaining == ["clip.MKV", "seoul.JPG"], "Folder returned to exact pre-task contents, got \(remaining)")
            print("PASS: Case 4 - Metadata update + Preserve OFF (JPG + MKV sidecar + HEIC) fully restored byte-for-byte")
        }

        // 5. Done (Discard) removes temporary undo backup & Registry cleanupAll works
        do {
            let folder = root.appendingPathComponent("case5-discard-cleanup")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let jpgURL = folder.appendingPathComponent("shot.JPG")
            try writeJPEG(to: jpgURL, dateTimeOriginal: "2026:07:05 15:00:00", offset: "+09:00")

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "[original]",
                timeZoneOverride: TimeZone(identifier: "Europe/London")!,
                renameEnabled: false,
                preserveOriginals: false,
                sortIntoSubfolders: false,
                updateCaptureMetadata: true
            )
            let s2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis,
                preserveOriginals: false,
                updateCaptureMetadata: true,
                retainRestoreBackup: true
            )
            let session = WorkRestoreSession(stageTwo: s2.undoRecord)
            session.registerBackup()
            let backupDir = s2.undoRecord!.backupDirectory!
            check(fm.fileExists(atPath: backupDir.path), "Backup dir present before Done")

            // Simulate app termination / Done cleanup
            WorkRestoreCleanupRegistry.shared.cleanupAll()
            check(!fm.fileExists(atPath: backupDir.path), "Backup dir removed on cleanup")
            check(fm.fileExists(atPath: jpgURL.path), "Updated output kept after Done")
            print("PASS: Case 5 - Done / Quit cleanup deletes temporary undo backup while keeping outputs")
        }

        // 6. Convert-only run (Rename OFF, Sort OFF, Convert Image ON) -> Restore
        do {
            let folder = root.appendingPathComponent("case6-convert-only")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let jpgURL = folder.appendingPathComponent("solo.JPG")
            try writeJPEG(to: jpgURL, dateTimeOriginal: "2026:07:06 09:00:00")

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "[original]",
                renameEnabled: false,
                preserveOriginals: false,
                sortIntoSubfolders: false,
                preferFastImageIO: true
            )
            let s2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis,
                preserveOriginals: false,
                updateCaptureMetadata: false,
                retainRestoreBackup: true
            )
            let s3 = try HEICConverter(bundle: bundle).convert(
                stageOneResult: analysis,
                format: .heic,
                quality: 85
            )
            let session = WorkRestoreSession(stageTwo: s2.undoRecord, stageThree: s3.undoRecord)
            check(session.hasRestorableChanges, "Convert-only run must be restorable")
            _ = try session.restore()
            let remaining = try fm.contentsOfDirectory(atPath: folder.path)
            check(remaining == ["solo.JPG"], "Convert-only restore removed HEIC/ and kept solo.JPG, got \(remaining)")
            print("PASS: Case 6 - Convert-only run restored cleanly")
        }

        // 7. External Finder conflict guard (never overwrite user-created file at original path)
        do {
            let folder = root.appendingPathComponent("case7-external-conflict")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let origURL = folder.appendingPathComponent("orig.JPG")
            try writeJPEG(to: origURL, dateTimeOriginal: "2026:07:07 08:00:00")

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                renameEnabled: true,
                preserveOriginals: false,
                sortIntoSubfolders: true
            )
            let s2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis,
                preserveOriginals: false,
                updateCaptureMetadata: false,
                retainRestoreBackup: true
            )
            // User manually places a brand-new file at orig.JPG before clicking Restore
            let userBytes = Data("user-created-file".utf8)
            try userBytes.write(to: origURL)

            let session = WorkRestoreSession(stageTwo: s2.undoRecord)
            var blocked = false
            do {
                _ = try session.restore()
            } catch WorkRestoreError.destinationOccupied(let name) {
                blocked = (name == "orig.JPG")
            }
            check(blocked, "Restore must fail with destinationOccupied when user created a file at orig.JPG")
            check(try Data(contentsOf: origURL) == userBytes, "User-created orig.JPG must NOT be overwritten")
            let movedOut = analysis.renamePlan[0].destinationURL
            check(fm.fileExists(atPath: movedOut.path), "Processed file must remain intact when preflight blocks")
            print("PASS: Case 7 - External Finder conflict guard protects user files from overwrite")
        }
    }
}
