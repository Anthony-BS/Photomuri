import Foundation
import ImageIO
import CoreGraphics

@main
struct MultiFormatAndSortingTests {
    static let fm = FileManager.default

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func writeImage(
        to url: URL,
        typeIdentifier: String,
        dateTimeOriginal: String = "2026:10:07 11:47:28",
        offset: String = "+09:00"
    ) throws {
        let context = CGContext(
            data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, typeIdentifier as CFString, 1, nil) else {
            fatalError("Cannot create image destination for \(typeIdentifier)")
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
        let root = fm.temporaryDirectory.appendingPathComponent("Photomuri-MultiFormat-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Mixed formats + simple rename only (Sort OFF, Preserve OFF)
        do {
            let folder = root.appendingPathComponent("case1-inplace-rename")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeImage(to: folder.appendingPathComponent("a.JPG"), typeIdentifier: "public.jpeg", dateTimeOriginal: "2026:05:01 10:00:01")
            try writeImage(to: folder.appendingPathComponent("b.HEIC"), typeIdentifier: "public.heic", dateTimeOriginal: "2026:05:01 10:00:02")
            try writeImage(to: folder.appendingPathComponent("c.PNG"), typeIdentifier: "public.png", dateTimeOriginal: "2026:05:01 10:00:03")
            try writeImage(to: folder.appendingPathComponent("d.TIFF"), typeIdentifier: "public.tiff", dateTimeOriginal: "2026:05:01 10:00:04")
            try writeImage(to: folder.appendingPathComponent("e.AVIF"), typeIdentifier: "public.avif", dateTimeOriginal: "2026:05:01 10:00:05")
            try Data("readme".utf8).write(to: folder.appendingPathComponent("notes.txt"))

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                renameEnabled: true,
                preserveOriginals: false,
                sortIntoSubfolders: false
            )
            check(analysis.mediaItems.count == 5, "Expected 5 images, got \(analysis.mediaItems.count)")
            check(analysis.ignoredFileCount == 1 && analysis.ignoredExtensions == ["TXT"], "Ignored files tracking")
            check(analysis.collisions.isEmpty, "No collisions")

            let stage2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis, preserveOriginals: false, updateCaptureMetadata: false
            )
            check(stage2.renamedCount == 5, "Renamed all 5 formats")
            for expected in [
                "260501_100001 a.JPG",
                "260501_100002 b.HEIC",
                "260501_100003 c.PNG",
                "260501_100004 d.TIFF",
                "260501_100005 e.AVIF",
                "notes.txt"
            ] {
                check(fm.fileExists(atPath: folder.appendingPathComponent(expected).path), "Missing in-place file \(expected)")
            }
            check(!fm.fileExists(atPath: folder.appendingPathComponent("JPG").path), "No JPG subfolder when Sort OFF")
            check(!fm.fileExists(atPath: folder.appendingPathComponent("HEIC").path), "No HEIC subfolder when Sort OFF & convert OFF")
            print("PASS: Case 1 - mixed JPG/HEIC/PNG/TIFF/AVIF in-place rename + ignored file tracking")
        }

        // 2. Sort ON + Preserve OFF vs Preserve ON on mixed HEIC + JPG
        for preserve in [false, true] {
            let folder = root.appendingPathComponent("case2-sort-preserve-\(preserve)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeImage(to: folder.appendingPathComponent("photo1.JPG"), typeIdentifier: "public.jpeg")
            try writeImage(to: folder.appendingPathComponent("photo2.HEIC"), typeIdentifier: "public.heic")

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                renameEnabled: true,
                preserveOriginals: preserve,
                sortIntoSubfolders: true
            )
            check(analysis.mediaItems.count == 2 && analysis.collisions.isEmpty, "Analyze mixed HEIC+JPG")
            let stage2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis, preserveOriginals: preserve, updateCaptureMetadata: false
            )
            check(stage2.renamedCount == 2, "Both renamed")
            check(fm.fileExists(atPath: folder.appendingPathComponent("JPG/261007_114728 photo1.JPG").path), "JPG in JPG/")
            check(fm.fileExists(atPath: folder.appendingPathComponent("HEIC/261007_114728 photo2.HEIC").path), "HEIC in HEIC/")
            check(fm.fileExists(atPath: folder.appendingPathComponent("photo1.JPG").path) == preserve, "Original JPG presence")
            check(fm.fileExists(atPath: folder.appendingPathComponent("photo2.HEIC").path) == preserve, "Original HEIC presence")
        }
        print("PASS: Case 2 - Sort ON with Preserve OFF/ON on mixed JPG+HEIC")

        // 3. Sort OFF + Preserve OFF + Convert Image ON -> renamed in-place, HEIC outputs STILL go into <workFolder>/HEIC
        do {
            let folder = root.appendingPathComponent("case3-sort-off-convert-on")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeImage(to: folder.appendingPathComponent("pic1.JPG"), typeIdentifier: "public.jpeg")
            try writeImage(to: folder.appendingPathComponent("pic2.PNG"), typeIdentifier: "public.png")
            try writeImage(to: folder.appendingPathComponent("pic3.HEIC"), typeIdentifier: "public.heic")

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                renameEnabled: true,
                preserveOriginals: false,
                sortIntoSubfolders: false
            )
            _ = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis, preserveOriginals: false, updateCaptureMetadata: false
            )
            let onlyJPEG = try HEICConverter(bundle: bundle).convert(
                stageOneResult: analysis, format: .heic, quality: 85, convertOnlyJPEG: true
            )
            check(onlyJPEG.convertedCount == 1 && onlyJPEG.skippedCount == 2, "Convert only JPEG converts 1/3")
            check(fm.fileExists(atPath: folder.appendingPathComponent("261007_114728 pic1.JPG").path), "JPG renamed in place")
            check(fm.fileExists(atPath: folder.appendingPathComponent("261007_114728 pic2.PNG").path), "PNG renamed in place")
            check(fm.fileExists(atPath: folder.appendingPathComponent("261007_114728 pic3.HEIC").path), "HEIC renamed in place")
            check(fm.fileExists(atPath: folder.appendingPathComponent("HEIC/261007_114728 pic1.heic").path), "Converted HEIC in HEIC/")
            check(!fm.fileExists(atPath: folder.appendingPathComponent("HEIC/261007_114728 pic2.heic").path), "PNG skipped when Convert only JPEG ON")
            print("PASS: Case 3 - Sort OFF + Convert only JPEG ON creates HEIC/ inside workFolder")
        }

        // 4. Convert only JPEG OFF (target HEIC & target AVIF) + same-stem JPG/HEIC pair no-collision
        do {
            let folder = root.appendingPathComponent("case4-convert-all-images")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeImage(to: folder.appendingPathComponent("solo_jpg.JPG"), typeIdentifier: "public.jpeg")
            try writeImage(to: folder.appendingPathComponent("solo_png.PNG"), typeIdentifier: "public.png")
            try writeImage(to: folder.appendingPathComponent("solo_tiff.TIFF"), typeIdentifier: "public.tiff")
            try writeImage(to: folder.appendingPathComponent("solo_heic.HEIC"), typeIdentifier: "public.heic")
            try writeImage(to: folder.appendingPathComponent("pair.JPG"), typeIdentifier: "public.jpeg")
            try writeImage(to: folder.appendingPathComponent("pair.HEIC"), typeIdentifier: "public.heic")

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                renameEnabled: true,
                preserveOriginals: false,
                sortIntoSubfolders: true
            )
            _ = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis, preserveOriginals: false, updateCaptureMetadata: false
            )
            let heicResult = try HEICConverter(bundle: bundle).convert(
                stageOneResult: analysis, format: .heic, quality: 85, convertOnlyJPEG: false
            )
            // solo_jpg, solo_png, solo_tiff converted (3); solo_heic and pair (already has HEIC) skipped (2)
            check(heicResult.convertedCount == 3 && heicResult.skippedCount == 2,
                  "HEIC convert-all: expected 3 converted / 2 skipped, got \(heicResult.convertedCount)/\(heicResult.skippedCount)")
            check(fm.fileExists(atPath: folder.appendingPathComponent("HEIC/261007_114728 solo_jpg.heic").path), "solo_jpg.heic")
            check(fm.fileExists(atPath: folder.appendingPathComponent("HEIC/261007_114728 solo_png.heic").path), "solo_png.heic")
            check(fm.fileExists(atPath: folder.appendingPathComponent("HEIC/261007_114728 solo_tiff.heic").path), "solo_tiff.heic")
            check(fm.fileExists(atPath: folder.appendingPathComponent("HEIC/261007_114728 pair.HEIC").path), "pair.HEIC preserved")

            // Converting to AVIF with convertOnlyJPEG == false converts all 5 shots (including solo_heic & pair!)
            let avifResult = try HEICConverter(bundle: bundle).convert(
                stageOneResult: analysis, format: .avif, quality: 85, convertOnlyJPEG: false
            )
            check(avifResult.convertedCount == 5 && avifResult.skippedCount == 0,
                  "AVIF convert-all: expected 5 converted, got \(avifResult.convertedCount)")
            print("PASS: Case 4 - Convert only JPEG OFF converts JPG/PNG/TIFF->HEIC (skipping existing HEIC) and all 5->AVIF")
        }

        // 5. Sort OFF + Preserve OFF + Rename OFF + TimeZone metadata update in-place on HEIC & PNG
        do {
            let folder = root.appendingPathComponent("case5-inplace-metadata")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeImage(to: folder.appendingPathComponent("img.HEIC"), typeIdentifier: "public.heic", dateTimeOriginal: "2026:07:01 12:00:00", offset: "+09:00")
            try writeImage(to: folder.appendingPathComponent("img2.PNG"), typeIdentifier: "public.png", dateTimeOriginal: "2026:07:01 12:00:00", offset: "+09:00")

            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                timeZoneOverride: TimeZone(identifier: "Europe/London")!,
                renameEnabled: false,
                preserveOriginals: false,
                sortIntoSubfolders: false,
                updateCaptureMetadata: true
            )
            check(analysis.collisions.isEmpty, "In-place metadata update should have no collisions")
            let stage2 = try StageTwoExecutor(bundle: bundle).execute(
                stageOneResult: analysis, preserveOriginals: false, updateCaptureMetadata: true
            )
            check(stage2.metadataUpdatedCount == 2, "Both HEIC and PNG metadata updated in-place")
            let reread = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder, renameTemplate: "[original]"
            )
            check(reread.timeZoneSummaries.count == 1 && reread.timeZoneSummaries[0].offsetSeconds == 3600,
                  "Updated HEIC/PNG offset verified as +01:00 (London DST), got \(reread.timeZoneSummaries)")

            // Same setup with preserveOriginals == true must report a collision instead of overwriting
            let blocked = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]",
                timeZoneOverride: TimeZone(identifier: "Asia/Seoul")!,
                renameEnabled: false,
                preserveOriginals: true,
                sortIntoSubfolders: false,
                updateCaptureMetadata: true
            )
            check(blocked.collisions.count == 2, "Preserve Originals + Sort OFF + Rename OFF + metadata update must block with collisions")
            print("PASS: Case 5 - in-place HEIC/PNG metadata update & Preserve Originals collision guard")
        }

        // 6. Preset backward compatibility for new optional fields
        do {
            var legacy = PresetSettings.defaults(timeZone: TimeZone(identifier: "Asia/Seoul")!)
            let data = try JSONEncoder().encode(legacy)
            var dict = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            dict.removeValue(forKey: "convertOnlyJPEG")
            dict.removeValue(forKey: "sortIntoSubfolders")
            let decoded = try JSONDecoder().decode(PresetSettings.self, from: JSONSerialization.data(withJSONObject: dict))
            check(decoded.convertsOnlyJPEG == true && decoded.sortsIntoSubfolders == true && decoded == legacy, "Legacy preset defaults")
            legacy.convertOnlyJPEG = false
            legacy.sortIntoSubfolders = false
            check(legacy != decoded, "Preset equality reflects new toggles")
            print("PASS: Case 6 - PresetSettings backward compatibility and equality")
        }
    }
}
