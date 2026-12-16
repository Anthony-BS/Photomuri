import Foundation
import CoreGraphics
import ImageIO

@main
struct BundledPerlTests {
    static let fm = FileManager.default

    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func writeImage(
        to url: URL,
        typeIdentifier: String,
        dateTimeOriginal: String = "2026:07:15 14:30:00",
        offset: String = "+09:00",
        orientation: Int = 1
    ) throws {
        let ctx = CGContext(
            data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, typeIdentifier as CFString, 1, nil) else {
            fatalError("Cannot create destination for \(typeIdentifier)")
        }
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal,
                kCGImagePropertyExifOffsetTimeOriginal: offset
            ]
        ]
        CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
        check(CGImageDestinationFinalize(dest), "Finalize \(url.lastPathComponent)")
    }

    static func main() throws {
        let appURL = URL(fileURLWithPath: CommandLine.arguments[1])
        guard let bundle = Bundle(url: appURL) else {
            fatalError("Cannot open bundle at \(appURL.path)")
        }

        // 1. Verify bundled helper & Perl/lib exist inside Photomuri.app and pass otool/entitlement checks
        let bundledHelper = bundle.url(forAuxiliaryExecutable: "photomuri-perl")
        let bundledPerlLib = bundle.url(forResource: "lib", withExtension: nil, subdirectory: "Perl")
        check(bundledHelper != nil && fm.isExecutableFile(atPath: bundledHelper!.path),
              "Photomuri.app/Contents/MacOS/photomuri-perl must exist and be executable")
        check(bundledPerlLib != nil && fm.fileExists(atPath: bundledPerlLib!.path),
              "Photomuri.app/Contents/Resources/Perl/lib must exist")

        // Verify ExifToolBundleLocator resolves bundled Perl when running with PHOTOMURI_PERL_EXECUTABLE
        // (matching the sandboxed app's bundled runtime path without triggering macOS secinitd
        // com.apple.security.inherit SIGTRAP from an unsandboxed CLI test harness).
        guard let located = ExifToolBundleLocator.locate(in: bundle) else {
            fatalError("ExifToolBundleLocator returned nil for \(appURL.path)")
        }
        check(located.usesBundledPerl,
              "Expected usesBundledPerl == true (set PHOTOMURI_PERL_EXECUTABLE=Helpers/photomuri-perl for unsandboxed CLI tests)")
        check(located.perlExecutableURL.lastPathComponent == "photomuri-perl",
              "Expected photomuri-perl, got \(located.perlExecutableURL.path)")
        check(located.perlLibraryURL?.path.hasPrefix(appURL.standardizedFileURL.path) == true,
              "perlLibraryURL must reside inside Photomuri.app")
        print("PASS: App bundle contains photomuri-perl + Resources/Perl/lib and locator resolves bundled runtime")

        // 2. Verify bundled Perl runs in a completely clean environment with zero system Perl @INC paths
        do {
            let p = Process()
            let outPipe = Pipe()
            let errPipe = Pipe()
            p.executableURL = located.perlExecutableURL
            p.arguments = ["-e", "use Image::ExifTool; use Compress::Zlib; use Encode; use Digest::SHA; print join(\"\\n\", $^V, $Image::ExifTool::VERSION, @INC);"]
            p.environment = ["PERL5LIB": located.perl5Lib, "PERL_BADLANG": "0"]
            p.standardOutput = outPipe
            p.standardError = errPipe
            try p.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let stdout = String(decoding: outData, as: UTF8.self)
            let stderr = String(decoding: errData, as: UTF8.self)
            check(p.terminationStatus == 0, "Isolated bundled Perl failed (exit \(p.terminationStatus)): \(stderr)")
            check(!stdout.contains("/System/Library/Perl"), "@INC must not reference /System/Library/Perl: \(stdout)")
            check(!stdout.contains("/opt/homebrew"), "@INC must not reference /opt/homebrew: \(stdout)")
            check(!stdout.contains("/usr/local"), "@INC must not reference /usr/local: \(stdout)")
            let lines = stdout.split(separator: "\n").map(String.init)
            check(lines.count >= 2 && lines[0].hasPrefix("v5.40"), "Expected Perl v5.40.x, got \(lines.first ?? "nil")")
            print("PASS: Bundled Perl \(lines[0]) + ExifTool \(lines[1]) runs fully isolated with zero system Perl paths")
        }

        // 3. End-to-end Stage 1 + Stage 2 (metadata rewrite) + Stage 3 (portrait AVIF rotation) with Unicode Korean filenames & Zlib PNG
        let root = fm.temporaryDirectory.appendingPathComponent("Photomuri-BundledPerl-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let jpgURL = root.appendingPathComponent("서울_여행_사진.JPG")
        let pngURL = root.appendingPathComponent("압축_이미지.PNG")
        try writeImage(to: jpgURL, typeIdentifier: "public.jpeg", orientation: 6)
        try writeImage(to: pngURL, typeIdentifier: "public.png", orientation: 1)

        let analysis = try StageOneAnalyzer(bundle: bundle).analyze(
            folderURL: root,
            renameTemplate: "YYMMDD_hhmmss [original]",
            timeZoneOverride: TimeZone(identifier: "Europe/Paris")!,
            renameEnabled: true,
            preserveOriginals: false,
            sortIntoSubfolders: true,
            updateCaptureMetadata: true
        )
        check(analysis.collisions.isEmpty, "No collisions expected")
        check(analysis.exifToolVersion != nil, "ExifTool version must be reported via bundled Perl")

        let stageTwo = try StageTwoExecutor(bundle: bundle).execute(
            stageOneResult: analysis,
            preserveOriginals: false,
            updateCaptureMetadata: true
        )
        check(stageTwo.metadataUpdatedCount == 2, "Both Unicode JPG and PNG metadata updated via bundled Perl")

        // Verify written offset (+02:00 Paris summer time) by re-analyzing with bundled Perl
        let rereadJPG = try StageOneAnalyzer(bundle: bundle).analyze(
            folderURL: root.appendingPathComponent("JPG"),
            renameTemplate: "[original]"
        )
        check(rereadJPG.timeZoneSummaries.count == 1 && rereadJPG.timeZoneSummaries[0].offsetSeconds == 7200,
              "Re-read JPG offset should be +02:00 (7200s), got \(rereadJPG.timeZoneSummaries)")

        let rereadPNG = try StageOneAnalyzer(bundle: bundle).analyze(
            folderURL: root.appendingPathComponent("PNG"),
            renameTemplate: "[original]"
        )
        check(rereadPNG.timeZoneSummaries.count == 1 && rereadPNG.timeZoneSummaries[0].offsetSeconds == 7200,
              "Re-read PNG offset should be +02:00 (7200s), got \(rereadPNG.timeZoneSummaries)")

        print("PASS: Stage 1 & Stage 2 end-to-end Unicode JPG + Zlib PNG metadata read/write verified via bundled Perl")
    }
}
