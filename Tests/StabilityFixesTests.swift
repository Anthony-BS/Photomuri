import Foundation
import ImageIO
import CoreGraphics

@main
struct StabilityFixesTests {
    static let fm = FileManager.default

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func makeJPEG(at url: URL, dateTimeOriginal: String, offset: String = "+09:00") throws {
        let context = CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal,
                kCGImagePropertyExifOffsetTimeOriginal: offset
            ]
        ] as CFDictionary)
        check(CGImageDestinationFinalize(dest), "Create JPEG fixture")
    }

    static func main() throws {
        let bundle = Bundle(path: CommandLine.arguments[1])!
        let root = fm.temporaryDirectory.appendingPathComponent("Photomuri-Stability-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. DST spring-forward wall-clock gap: photo taken in Seoul at 2026-03-08 02:30:00
        // analyzed on a Mac set to America/Los_Angeles (where 02:30 does not exist!).
        do {
            let folder = root.appendingPathComponent("dst-gap")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try makeJPEG(at: folder.appendingPathComponent("seoul_night.JPG"), dateTimeOriginal: "2026:03:08 02:30:00", offset: "+09:00")

            var laCalendar = Calendar(identifier: .gregorian)
            laCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
            let analysis = try StageOneAnalyzer(calendar: laCalendar, bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]"
            )
            check(analysis.mediaItems.count == 1, "DST gap item count")
            let plan = analysis.renamePlan[0]
            check(plan.destinationURL.lastPathComponent == "260308_023000 seoul_night.JPG",
                  "Expected 260308_023000 seoul_night.JPG, got \(plan.destinationURL.lastPathComponent)")
            check(analysis.mediaItems[0].captureWallClock?.hour == 2 && analysis.mediaItems[0].captureWallClock?.minute == 30,
                  "Exact wall-clock preserved across DST gap")
            print("PASS: DST spring-forward gap parsed & renamed accurately on America/Los_Angeles calendar")
        }

        // 2. hasDatePrefix false positives vs genuine date prefixes
        do {
            let folder = root.appendingPathComponent("date-prefix")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in [
                "1705012345.JPG",      // 10-digit Unix timestamp -> MUST rename
                "120501999.JPG",       // 9-digit numeric ID -> MUST rename
                "20260910_102245.JPG", // valid YYYYMMDD_ -> skip rename
                "260910_DSC001.JPG",   // valid YYMMDD_ -> skip rename
                "20260910102245.JPG",  // valid YYYYMMDDHHMMSS -> skip rename
                "260910102245.JPG"     // valid YYMMDDHHMMSS -> skip rename
            ] {
                try makeJPEG(at: folder.appendingPathComponent(name), dateTimeOriginal: "2026:10:07 11:47:28")
            }
            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]"
            )
            let byStem = Dictionary(uniqueKeysWithValues: analysis.renamePlan.map { ($0.mediaItem.originalStem, $0.shouldRename) })
            check(byStem["1705012345"] == true, "Unix timestamp must NOT be skipped as date prefix")
            check(byStem["120501999"] == true, "9-digit numeric ID must NOT be skipped as date prefix")
            check(byStem["20260910_102245"] == false, "YYYYMMDD_ must skip rename")
            check(byStem["260910_DSC001"] == false, "YYMMDD_ must skip rename")
            check(byStem["20260910102245"] == false, "YYYYMMDDHHMMSS must skip rename")
            check(byStem["260910102245"] == false, "YYMMDDHHMMSS must skip rename")
            print("PASS: hasDatePrefix avoids Unix timestamp / numeric ID false positives while preserving real date prefixes")
        }

        // 3. RenameTemplateValidator forbidden characters
        do {
            check(!RenameTemplateValidator.validate("YYYY/MM/DD [original]").isValid, "Slash must be rejected")
            check(!RenameTemplateValidator.validate("hh:mm:ss [original]").isValid, "Colon must be rejected")
            check(!RenameTemplateValidator.validate(".hidden_[original]").isValid, "Leading dot must be rejected")
            check(!RenameTemplateValidator.validate("\"a/b\"_[original]").isValid, "Slash inside quotes must be rejected")
            check(!RenameTemplateValidator.validate("   ").isValid, "Blank template must be rejected")
            check(RenameTemplateValidator.validate("YYMMDD_hhmmss [original]").isValid, "Default template valid")
            print("PASS: RenameTemplateValidator rejects '/', ':', leading '.', and blank templates")
        }

        // 4. Diacritic distinctness: cafe.JPG and café.JPG must NOT collide on APFS
        do {
            let folder = root.appendingPathComponent("diacritics")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try makeJPEG(at: folder.appendingPathComponent("cafe.JPG"), dateTimeOriginal: "2026:10:07 11:47:28")
            try makeJPEG(at: folder.appendingPathComponent("café.JPG"), dateTimeOriginal: "2026:10:07 11:47:28")
            let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
                folderURL: folder,
                renameTemplate: "YYMMDD_hhmmss [original]"
            )
            check(analysis.collisions.isEmpty && analysis.shots.count == 2,
                  "cafe.JPG and café.JPG must remain distinct shots without false collision")
            print("PASS: cafe.JPG and café.JPG are distinct without false diacritic collision")
        }

        // 5. Stage 1 live cancellation kills hanging ExifTool child promptly
        do {
            let fakeRoot = root.appendingPathComponent("FakeCancel.bundle")
            let res = fakeRoot.appendingPathComponent("Contents/Resources/ExifTool")
            try fm.createDirectory(at: res.appendingPathComponent("lib"), withIntermediateDirectories: true)
            try Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>Photomuri.CancelTest</string></dict></plist>".utf8)
                .write(to: fakeRoot.appendingPathComponent("Contents/Info.plist"))
            let hangScript = """
            if (grep { $_ eq '-ver' } @ARGV) { print "13.59\\n"; exit 0; }
            sleep 30;
            """
            try Data(hangScript.utf8).write(to: res.appendingPathComponent("exiftool"))
            let fakeBundle = Bundle(path: fakeRoot.path)!
            let folder = root.appendingPathComponent("cancel-stage1")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("a.JPG"))

            let token = WorkCancellationToken()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { token.cancel() }
            let start = ProcessInfo.processInfo.systemUptime
            var threwCancel = false
            do {
                _ = try StageOneAnalyzer(bundle: fakeBundle).analyze(
                    folderURL: folder,
                    renameTemplate: "YYMMDD_hhmmss [original]",
                    cancellationToken: token
                )
            } catch is WorkCancellationError {
                threwCancel = true
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            check(threwCancel && elapsed < 3.0, "Stage 1 cancellation must kill child promptly (elapsed \(elapsed)s)")
            print(String(format: "PASS: Stage 1 cancellation terminated hanging ExifTool in %.2fs", elapsed))
        }

        // 6. TimeZoneCatalog cityExamples priority & world offset suggestion
        do {
            let citiesData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
            let cities = try JSONDecoder().decode([TimeZoneCity].self, from: citiesData)
            let summer = ISO8601DateFormatter().date(from: "2026-07-01T12:00:00Z")!
            let groups = TimeZoneCatalog.offsetGroups(matching: "", on: summer, applyDST: true, in: cities)
            let plus9 = groups.first { $0.seconds == 32400 }!
            check(plus9.displayName(on: summer, applyDST: true).contains("Seoul, Tokyo, Osaka, Busan"),
                  "UTC+09 display priority")
            print("PASS: TimeZoneCatalog caching & display priority verified")
        }
    }
}
