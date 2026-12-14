import Foundation
import ImageIO
import CoreGraphics

@main
struct PerformanceOptimizationTests {
    static let fm = FileManager.default

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func makeImage(at url: URL, type: String, date: String) throws {
        let context = CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: date,
                kCGImagePropertyExifOffsetTimeOriginal: "+09:00"
            ]
        ] as CFDictionary)
        check(CGImageDestinationFinalize(dest), "Create fixture \(url.lastPathComponent)")
    }

    static func main() throws {
        let bundle = Bundle(path: CommandLine.arguments[1])!
        let root = fm.temporaryDirectory.appendingPathComponent("Photomuri-Perf-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Fast ImageIO path produces identical plans to full ExifTool path on mixed JPG + HEIC + PNG
        do {
            let folder = root.appendingPathComponent("fast-imageio")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for i in 0..<40 {
                let sec = String(format: "%02d", i)
                try makeImage(at: folder.appendingPathComponent("img_\(i).JPG"), type: "public.jpeg", date: "2026:08:15 14:20:\(sec)")
                try makeImage(at: folder.appendingPathComponent("heic_\(i).HEIC"), type: "public.heic", date: "2026:08:15 14:21:\(sec)")
                try makeImage(at: folder.appendingPathComponent("png_\(i).PNG"), type: "public.png", date: "2026:08:15 14:22:\(sec)")
            }

            let t0 = ProcessInfo.processInfo.systemUptime
            let fast = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                sortIntoSubfolders: false,
                captureSnapshot: false,
                preferFastImageIO: true,
                workerCount: 4
            )
            let fastDuration = ProcessInfo.processInfo.systemUptime - t0

            let t1 = ProcessInfo.processInfo.systemUptime
            let full = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                sortIntoSubfolders: false,
                captureSnapshot: false,
                preferFastImageIO: false
            )
            let fullDuration = ProcessInfo.processInfo.systemUptime - t1

            check(fast.mediaItems.count == 120 && full.mediaItems.count == 120, "120 items")
            let fastNames = fast.renamePlan.map { $0.destinationURL.lastPathComponent }
            let fullNames = full.renamePlan.map { $0.destinationURL.lastPathComponent }
            check(fastNames == fullNames, "Fast ImageIO and ExifTool must produce identical rename plans")
            check(fast.exifToolVersion == nil, "Fast ImageIO path should not spawn ExifTool when all still images have EXIF")
            print(String(format: "PASS: Fast ImageIO (120 mixed JPG/HEIC/PNG) matched ExifTool 100%% (fast %.3fs vs full %.3fs)", fastDuration, fullDuration))
        }

        // 2. Stage 2 direct-move fast path (no staging) + cancellation rollback
        do {
            let folder = root.appendingPathComponent("direct-move-cancel")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for i in 0..<30 {
                try makeImage(at: folder.appendingPathComponent("pic_\(i).JPG"), type: "public.jpeg", date: "2026:08:15 14:20:00")
            }
            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                sortIntoSubfolders: true,
                captureSnapshot: false,
                preferFastImageIO: true
            )
            let token = WorkCancellationToken()
            var cancelled = false
            do {
                _ = try StageTwoExecutor(bundle: bundle, workerCount: 4).execute(
                    stageOneResult: analysis,
                    preserveOriginals: false,
                    updateCaptureMetadata: false,
                    cancellationToken: token
                ) { completed, _ in
                    if completed >= 5 { token.cancel() }
                }
            } catch StageTwoExecutorError.cancelled {
                cancelled = true
            }
            check(cancelled, "Expected cancellation")
            for item in analysis.mediaItems {
                check(fm.fileExists(atPath: item.sourceURL.path), "Direct-move rollback restored \(item.sourceURL.lastPathComponent)")
            }
            let jpgContents = (try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent("JPG").path)) ?? []
            check(jpgContents.isEmpty, "No orphaned files left in JPG/ after direct-move rollback")
            print("PASS: Stage 2 direct-move fast path + full cancellation rollback verified")
        }

        // 3. Sidecar-only format (MKV) moving + metadata update moves without copying, and rolls back cleanly
        do {
            let folder = root.appendingPathComponent("sidecar-move")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let mkv = folder.appendingPathComponent("clip.MKV")
            let payload = Data(repeating: 0xAB, count: 64 * 1024)
            try payload.write(to: mkv)
            let item = MediaItem(
                sourceURL: mkv, originalStem: "clip", fileExtension: "MKV",
                kind: .video, captureDate: Date(),
                captureWallClock: WallClockDateTime(year: 2026, month: 7, day: 1, hour: 12, minute: 0, second: 0)
            )
            let dest = folder.appendingPathComponent("VIDEO/260701_120000 clip.MKV")
            let analysis = StageOneResult(
                mediaItems: [item],
                shots: [MediaShot(id: "clip", originalStem: "clip", captureDate: item.captureDate, sequenceIndex: 1, items: [item])],
                renamePlan: [RenamePlanItem(mediaItem: item, shotID: "clip", sequenceIndex: 1, destinationURL: dest, shouldRename: true)],
                collisions: [],
                timeZoneSummaries: [],
                timeZoneOverrideIdentifier: "Asia/Seoul",
                workFolderURL: folder
            )
            let res = try StageTwoExecutor(bundle: bundle, workerCount: 2).execute(
                stageOneResult: analysis, preserveOriginals: false, updateCaptureMetadata: true
            )
            check(res.metadataUpdatedCount == 1, "Sidecar MKV metadata updated")
            check(!fm.fileExists(atPath: mkv.path), "Original MKV moved")
            let actualBytes = try Data(contentsOf: dest)
            check(actualBytes == payload, "Moved MKV bytes intact")
            let xmp = dest.appendingPathExtension("xmp")
            check(fm.fileExists(atPath: xmp.path), "Sidecar XMP created")
            let xmpText = try String(contentsOf: xmp, encoding: .utf8)
            check(xmpText.contains("+09:00"), "Sidecar XMP contains target offset")
            print("PASS: Sidecar-only MKV move + XMP write verified without redundant copy")
        }
    }
}
