import SwiftUI
import AppKit

@main
struct PhotomuriApp: App {
    @NSApplicationDelegateAdaptor(PhotomuriApplicationDelegate.self)
    private var applicationDelegate
    @StateObject private var presetStore = PresetStore()

    var body: some Scene {
        WindowGroup {
            ContentView(presetStore: presetStore)
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            PhotomuriHelpCommands()
        }

        Window("Photomuri Help", id: "photomuri-help") {
            PhotomuriManualView()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Window("About Photomuri", id: "photomuri-information") {
            PhotomuriInformationView()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Window("Open Source & Third-Party Notices", id: "open-source-notices") {
            OpenSourceNoticesView()
        }
        .defaultSize(width: 640, height: 600)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}

@MainActor
private final class PhotomuriApplicationDelegate: NSObject, NSApplicationDelegate {
    private let folderService = PhotomuriFolderService()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.servicesProvider = folderService
        NSUpdateDynamicServices()

        // Load the bundled icon directly so a stale Launch Services icon does
        // not determine the running application's Dock appearance.
        guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: iconURL) else {
            return
        }
        NSApplication.shared.applicationIconImage = dockIcon(from: icon)
    }

    func applicationWillTerminate(_ notification: Notification) {
        WorkRestoreCleanupRegistry.shared.cleanupAll()
    }

    private func dockIcon(from artwork: NSImage) -> NSImage {
        // macOS does not mask an image assigned to applicationIconImage.
        // Render only the Dock presentation; keep the supplied artwork intact.
        let canvasSize = NSSize(width: 1024, height: 1024)
        let image = NSImage(size: canvasSize)
        image.lockFocus()
        defer { image.unlockFocus() }

        let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
        let shape = NSBezierPath(roundedRect: tile, xRadius: 184, yRadius: 184)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowBlurRadius = 24
        shadow.shadowOffset = NSSize(width: 0, height: -12)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        artwork.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return image
    }
}

private struct PhotomuriHelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Photomuri…") {
                openWindow(id: "photomuri-information")
            }
        }
        CommandGroup(replacing: .help) {
            Button("Photomuri Help") {
                openWindow(id: "photomuri-help")
            }
            .keyboardShortcut("?", modifiers: .command)
            Button("Photomuri Support") {
                if let url = URL(string: "https://anthony-bs.github.io/Photomuri/support.html") {
                    openURL(url)
                }
            }
            Button("Privacy Policy") {
                if let url = URL(string: "https://anthony-bs.github.io/Photomuri/privacy.html") {
                    openURL(url)
                }
            }
            Divider()
            Button("About Photomuri…") {
                openWindow(id: "photomuri-information")
            }
        }
    }
}

private enum ManualTopic: String, CaseIterable, Identifiable {
    case gettingStarted = "Getting Started"
    case rename = "Rename Files"
    case conversion = "HEIC & AVIF"
    case timeZones = "Time Zones"
    case presets = "Presets"
    case safety = "Preserve Originals"
    case results = "Results & Logs"
    case finder = "Finder Service"
    case troubleshooting = "Troubleshooting"

    var id: String { rawValue }
}

private struct PhotomuriManualView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTopic: ManualTopic? = .gettingStarted

    private var topic: ManualTopic { selectedTopic ?? .gettingStarted }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Photomuri")
                        .font(.title3).fontWeight(.semibold)
                        .padding(.horizontal, 16).padding(.top, 20)
                    Text("User Guide")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                    List(ManualTopic.allCases, selection: $selectedTopic) { entry in
                        Text(entry.rawValue).tag(entry)
                            .padding(.vertical, 3)
                    }
                    .listStyle(.sidebar)
                    .accessibilityLabel("Help Topics")
                }
                .frame(width: 190)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(topic.rawValue).font(.title2).fontWeight(.semibold)
                        topicContent
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                    .textSelection(.enabled)
                }
                .id(topic)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text("This guide is available offline.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 780, height: 580)
    }

    @ViewBuilder
    private var topicContent: some View {
        switch topic {
        case .gettingStarted:
            paragraph("Before your first run", "Try a small test folder first. Turn on Preserve Originals to work on copies while keeping the source media unchanged.")
            paragraph("1. Choose a Location", "Click Choose… or drop one folder onto the app. Photomuri processes supported photos (JPG, HEIC/HEIF/HIF, AVIF, PNG, TIFF, WebP, GIF, JXL, BMP), RAW files, and videos directly inside that folder, not media in its subfolders. Hidden files and unsupported file types are ignored and reported in the summary.")
            paragraph("2. Set your options", "Choose a Preset or adjust Rename Files, Convert Image (with optional Convert only JPEG), time zone review, Preserve Originals, and Sort into Subfolders by Format.")
            paragraph("3. Click Start", "With Preserve Originals on, processing starts without an original-file confirmation. With it off, confirm that original files will be modified.")
            paragraph("4. Review and finish", "When enabled, review capture time zones and choose Continue. The Location field shows progress; the completion window displays the outcome, unsupported file counts, and warnings.")
            paragraph("Output folders", "With Sort into Subfolders by Format on, Photomuri creates format subfolders (such as JPG, HEIC, PNG, TIFF, RAW, VIDEO) within the Location. With it off, files are renamed/updated directly in the Location. Generated HEIC or AVIF copies are always saved in a HEIC or AVIF subfolder inside the Location. Original file extensions are retained when renaming.")
            callout("Already sorted subfolders are not scanned on later runs. If you preserved originals, running the same folder again can encounter output-name conflicts; existing results are never silently overwritten.")
        case .rename:
            paragraph("Template and preview", "Enable Rename Files and enter a template. Preview shows an example filename, not an actual selected photo. The (i) button next to Rename Files opens the token guide. Turning the option off keeps filenames unchanged while still applying sorting or metadata updates if enabled.")
            codeExample("Default template", "YYMMDD_hhmmss [original]", result: "260910_102245 DSC_1234.JPG")
            VStack(alignment: .leading, spacing: 8) {
                Text("Available tokens").font(.headline)
                token("YY / YYYY", "2-digit / 4-digit year")
                token("MM / DD", "2-digit month / day")
                token("hh / mm / ss", "24-hour time / minute / second")
                token("[original]", "Original filename without its extension")
                token("[s1]", "1–9, then repeat from 1")
                token("[s2]", "01–99, then repeat from 01")
                token("[s3]", "001–999, then repeat from 001")
                token("[s4]", "0001–9999, then repeat from 0001")
                token("[s5]", "00001–99999, then repeat from 00001")
                token("\"text\"", "Literal text; double quotes are not included")
            }
            codeExample("Custom text and sequence", "YYMMDD_hhmmss [original]_[s5]_\"abc\"", result: "260910_102245 DSC_1234_00001_abc.JPG")
            paragraph("Spaces, quotes and shot numbering", "Spaces and underscores stay where you enter them. Filenames cannot contain '/', ':', line breaks, or start with '.'. Token-like text inside double quotes is literal text. Sequence numbers advance per shot, not per file: image/RAW files with the same original stem share one sequence number. Shot ordering follows capture time, with the original name used to break ties.")
            paragraph("Automatic rename skip", "A filename beginning with a valid YYMMDD or YYYYMMDD date (followed by a separator or a valid 6-digit time) keeps its existing name. Numeric IDs or Unix timestamps are not skipped. Time zone changes do not force already-dated files to be renamed, while sorting and requested metadata updates can still run.")
            callout("Photomuri calculates destination filenames before changing media and checks for conflicts. A repeating sequence can produce duplicates; [original] or a wider sequence can help avoid them.")
        case .conversion:
            paragraph("What is converted?", "Enable Convert Image, choose a Format (HEIC or AVIF), and enter a Quality from 1 to 100. With Convert only JPEG on (default), only shots containing a JPG/JPEG are converted. Turn Convert only JPEG off to convert any supported still image format (such as PNG, TIFF, WebP, GIF, BMP, JXL, or HEIC→AVIF). Shots that already contain the target format, RAW-only shots, and videos are skipped.")
            paragraph("Output location", "Converted images are always saved inside a HEIC or AVIF subfolder in the working Location, even when Sort into Subfolders by Format is turned off.")
            paragraph("Quality 85", "85 is the default encoder quality setting, not 85% of the original file size or a measured percentage of visual fidelity. HEIC and AVIF use different codecs, so equal quality numbers do not guarantee equal appearance or output sizes.")
            compressionGuide
            paragraph("Choosing quality", "Lower quality usually reduces file size and can introduce more visible artifacts. Higher quality generally uses more space. Conversion at 85 is lossy. Quality 100 does not recover detail lost in the original image and is not a byte-for-byte archive of it. Inspect fine detail, text, shadows and gradients at full size before choosing your preferred setting.")
            paragraph("Resolution and orientation", "Photomuri does not resize the photo during conversion. It preserves pixel dimensions and carries orientation through the output; AVIF rotation is also recorded in its container. Display behavior can vary between viewers.")
            callout("Smaller output files do not automatically free disk space. Photomuri keeps your source images as well as their HEIC/AVIF copies; preserved originals also take space.")
        case .timeZones:
            paragraph("Review before changes", "Enable Review & Change Time Zone to see time zones detected in the files before processing. Use Recorded Time Zone keeps the capture time and time zone recorded by the camera. Photomuri cannot determine whether a camera's time zone setting was correct in real life.")
            paragraph("Change Time Zone", "Select Change Time Zone, then search a city, country or country code in English or Korean. Results are grouped by UTC offset. Use the arrow at the end of a row to choose a specific city: cities with the same offset can have different daylight saving rules.")
            paragraph("Apply DST", "Enabled by default, Apply DST uses the selected city's daylight saving rules on each file's capture date. Turn it off to use that city's standard time. A city name with * means DST applies on the preview capture date, not necessarily on every date in the batch.")
            paragraph("Update Metadata to Match Time Zone", "This option is available only when time zone review is enabled, and writes changes only when you choose a different time zone. With it off, selected time zone handling affects calculated filenames without writing matching metadata. With it on, supported photo (including JPG, HEIC/HEIF/HIF, AVIF, PNG, TIFF, WebP, GIF, JXL), RAW and video metadata are updated; formats without embedded-write support (such as BMP, MKV, AVI, SRF) use XMP sidecars.")
            paragraph("Missing or previously edited metadata", "Files without reliable time zone information need extra care. Some fall back to file dates. If another app changed only file creation dates or names while leaving capture metadata untouched, values can disagree. Test copies and inspect the detailed log instead of assuming a conversion will repair conflicting metadata.")
            callout("Region rules and bilingual search work offline using macOS time zone data and the bundled city list. Each file uses its own capture date. A selected region is applied to the whole batch; split trips into separate folders if they require different regions.")
        case .presets:
            paragraph("Select and save", "Choose a Preset to apply saved options. Click Save… to name the current settings. Update Current Preset overwrites the selected custom preset; Save as New Preset creates another. Location is not included in presets.")
            paragraph("Default", "Default cannot be overwritten, renamed or deleted. Its starting options are: Rename Files on, template YYMMDD_hhmmss [original], Convert Image on (HEIC, Convert only JPEG on, quality 85), time zone review on, metadata updates on, Apply DST on, Preserve Originals off, and Sort into Subfolders by Format on. The initial region follows the Mac's time zone.")
            paragraph("Manage…", "Use Manage… to select a saved preset, rename it or delete it. Rename and Delete are disabled for Default.")
            paragraph("After restarting", "The app restores your last-used settings and Location, rather than automatically resetting to Default. The Preset field is blank when those settings do not match a saved preset. Selecting a preset does not replace the Location.")
        case .safety:
            paragraph("Preserve Originals", "On: source media stay in the original Location with their existing names and metadata. Photomuri processes copies into format subfolders (when Sort into Subfolders by Format is on) or with renamed filenames in the Location. Off: source media are moved/renamed directly and may have metadata changed. The original-file confirmation appears only when Preserve Originals is off.")
            paragraph("Sort into Subfolders by Format", "On (default): files are placed into format subfolders (JPG, HEIC, PNG, TIFF, RAW, VIDEO, etc.), even when only Rename Files is enabled. Off: files are renamed or updated directly inside the Location without format subfolders. Converted HEIC/AVIF outputs are still placed in a HEIC or AVIF subfolder inside the Location.")
        case .results:
            paragraph("Progress", "The three processing stages are 1/3 Analyzing Files, 2/3 Renaming & Sorting Files and 3/3 Converting to HEIC/AVIF. Each stage shows completed items / total items, and the blue fill follows that ratio. Concurrency is tuned automatically for your Mac's Apple Silicon chip, core count, and memory: fast ImageIO analysis runs when time-zone review is off, larger folders run parallel ExifTool batches, and HEIC and AVIF use separate worker limits suited to each encoder. Conversion counts eligible shots and is skipped when Convert Image is off.")
            paragraph("Read the completion window", "File Analysis shows the total supported files broken down by format and pairs, plus a count of ignored unsupported files when present. File Processing reports renamed and skipped filenames. Conversion reports converted and skipped shots.")
            paragraph("Environment & Safety Checks", "This separate section lists the bundled ExifTool version (when invoked) and preflight disk-space/write-access checks. Review warnings and errors before assuming every file was successfully processed.")
            paragraph("Open Output Folder", "Opens the working Location in Finder.")
            paragraph("Restore", "Available in the completion window while it remains open. Click Open Output Folder to inspect your results first; if you want to revert, click Restore to undo renames, folder moves, metadata updates, and generated HEIC/AVIF files, and remove any newly created empty folders. Clicking Done or closing the window immediately removes any temporary backup files.")
            paragraph("Save Detailed Log…", "Saves a text report with settings, timestamps, analysis, source and destination paths, metadata details, conflicts and warnings. Review it before sharing: it can contain personal folder paths, filenames and capture metadata.")
            paragraph("Cancellation is not a full undo", "Click Cancel Task while working. During analysis, running metadata readers are stopped promptly before any files change. During file processing, Photomuri attempts to roll back that stage. During conversion, it removes outputs created in that conversion stage but keeps completed renaming and sorting results. Check the completion report for rollback errors.")
        case .finder:
            paragraph("Send a folder from Finder", "Right-click one folder in Finder and choose Services → Organize with Photomuri. The service brings the folder into Photomuri as its Location. It does not start processing; review options and click Start yourself.")
            paragraph("If the service is not listed", "Launch Photomuri once, then check macOS System Settings → Keyboard → Keyboard Shortcuts → Services. The exact settings layout can vary with macOS. Enable Organize with Photomuri if needed. Finder may need a moment or a restart to refresh its service list.")
            paragraph("Folder input only", "Select one local folder, not individual photos, an app package or several folders. You can also use Choose… or drag a folder onto the main window.")
            callout("The built-in service does not require a separate Automator workflow. Old Automator workflows can still appear as separate entries if you installed them previously.")
            Link("Apple: Using services on Mac (internet required)",
                 destination: URL(string: "https://support.apple.com/guide/mac-help/mchlp1012/mac")!)
                .font(.caption)
        case .troubleshooting:
            paragraph("Supported input files", "Photomuri scans still images (JPG/JPEG/JPE, HEIC/HEIF/HIF, AVIF, PNG, TIF/TIFF, WebP, GIF, JXL, BMP), common RAW extensions (including NEF, ARW, CR2, CR3, DNG, RAF, RW2 and more), and video containers (MOV, MP4, M4V, AVI, MKV, MTS, M2TS, WEBM). Recognizing a file extension does not guarantee every camera tag is writable; unsupported files are ignored and reported in the summary.")
            paragraph("Filename conflicts", "Photomuri will not silently overwrite an existing destination. Check the report, change the template or use a fresh working folder with a few test copies. When Preserve Originals is on and Sort into Subfolders by Format is off, metadata updates on files whose filename does not change are blocked to protect the original file.")
            paragraph("Folder access or disk space", "Select the folder again using Choose… to refresh access. Confirm that it is writable and that sufficient space exists for copies and conversion outputs. Cloud files must be available locally; online-only placeholders may fail to read.")
            paragraph("RAW metadata warnings", "Metadata support comes from the bundled ExifTool and standalone Perl runtime, not Apple's ability to develop that RAW image. A new camera may need a newer ExifTool in a future app update. Check About Photomuri → Open Source Notices… for the bundled versions and official websites. Do not assume a file-date fallback is the true capture time.")
            paragraph("Conversion unavailable or rotated display", "Check that the shot contains an eligible still image (and turn off Convert only JPEG if converting non-JPEG formats like PNG, TIFF, WebP or HEIC→AVIF) and that the selected encoder is available on your Mac. Try HEIC if AVIF cannot be encoded, and verify orientation in another viewer. Shots already in the target format, RAW-only files and videos are skipped.")
            paragraph("Unexpected capture time", "Compare recorded offsets and the detailed log. File creation time, embedded capture time and an already-renamed filename can disagree after previous edits. Choose the intended region on test copies first; do not assume every mixed-region file needs the same correction.")
        }
    }

    private var compressionGuide: some View {
        VStack(alignment: .leading, spacing: 12) {
            paragraph("How much smaller at 85?", "For large camera JPGs similar to our small test batch, a rough estimate is about 50–80% smaller per converted file: a 10 MB JPG might become roughly 2–5 MB. This is an estimate, not a guaranteed range or a claim of equal visual quality.")
            paragraph("Measured examples at quality 85", "Three high-resolution camera JPGs were converted with Photomuri's own Apple ImageIO pipeline on a Mac. HEIC files were about 60–83% smaller; AVIF files were about 52–81% smaller. Pixel dimensions were unchanged. These three samples are not a general benchmark.")
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("Original JPG").fontWeight(.medium)
                    Text("HEIC").fontWeight(.medium)
                    Text("AVIF").fontWeight(.medium)
                }
                Divider().gridCellColumns(3)
                GridRow { Text("13.6 MB"); Text("2.6 MB (−81%)"); Text("2.6 MB (−81%)") }
                GridRow { Text("14.3 MB"); Text("5.7 MB (−60%)"); Text("6.9 MB (−52%)") }
                GridRow { Text("19.5 MB"); Text("3.4 MB (−83%)"); Text("4.1 MB (−79%)") }
            }
            .font(.caption)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            callout("Reduction varies with original JPG quality, noise, detail, resolution, metadata and the macOS encoder. An already-small JPG may shrink much less or even produce a larger output. AVIF is not always smaller than HEIC at the same numeric quality. Test your own photos before planning capacity or deleting originals.")
            VStack(alignment: .leading, spacing: 6) {
                Text("Format references (internet required)")
                    .font(.caption).foregroundStyle(.secondary)
                Link("Apple: HEIF and HEVC media", destination: URL(string: "https://support.apple.com/116944")!)
                Link("AOMedia: What is AVIF?", destination: URL(string: "https://aomedia.org/specifications/avif/")!)
            }
            .font(.caption)
        }
    }

    private func paragraph(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(body).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func callout(_ body: String) -> some View {
        Text(body).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func token(_ name: String, _ description: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(name).font(.system(.callout, design: .monospaced))
                .frame(width: 120, alignment: .leading)
            Text(description).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func codeExample(_ title: String, _ template: String, result: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(template).font(.system(.caption, design: .monospaced))
            Text("→ \(result)").font(.system(.caption, design: .monospaced))
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct PhotomuriInformationView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    private var versionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.4"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "Version \(short) (\($0))" } ?? "Version \(short)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Photomuri")
                        .font(.largeTitle)
                        .fontWeight(.semibold)
                    Text(versionText)
                        .foregroundStyle(.secondary)
                    Text("Copyright © 2026 Bosung Kim (BYAstra).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Text("Organize photos and videos offline on your Mac.")
                .font(.headline)

            VStack(alignment: .leading, spacing: 14) {
                feature("Rename & Sort", systemImage: "folder",
                        detail: "Rename photos, RAW files and videos using capture times and custom templates, and optionally sort them into folders by format.")
                feature("Convert Image (HEIC & AVIF)", systemImage: "photo",
                        detail: "Create high-efficiency HEIC or AVIF copies from JPEG or all supported still image formats while preserving EXIF capture timestamps.")
                feature("Capture Time Zones", systemImage: "globe",
                        detail: "Review recorded time zones, choose a different region, and optionally update metadata to match.")
                feature("Preserve Originals & Restore", systemImage: "arrow.uturn.backward.circle",
                        detail: "Keep source media unchanged with copies, or inspect results and restore to the pre-task state from the completion window.")
            }

            Divider()

            Text("All media processing runs 100% offline on your Mac. Photomuri bundles ExifTool, a standalone Perl runtime, and GeoNames city data, and uses Apple ImageIO for image conversion.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Open Source Notices…") {
                    openWindow(id: "open-source-notices")
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func feature(_ title: String, systemImage: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct OpenSourceNoticesView: View {
    @State private var exifToolVersion = "Checking…"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "doc.text.fill")
                        .font(.title)
                        .foregroundStyle(.blue)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Open Source & Third-Party Notices")
                            .font(.title2)
                            .fontWeight(.semibold)
                        Text("Software and data bundled with Photomuri")
                            .foregroundStyle(.secondary)
                    }
                }

                Label {
                    Text(
                        "Thank you to the developers and contributors of ExifTool, Perl, and GeoNames for making their software and data available under permissive licenses."
                    )
                } icon: {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(.pink)
                }
                .font(.callout)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))

                // 1. ExifTool
                VStack(alignment: .leading, spacing: 10) {
                    Text("ExifTool")
                        .font(.headline)

                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        GridRow {
                            Text("Bundled Version").fontWeight(.medium)
                            Text(exifToolVersion).textSelection(.enabled)
                        }
                        GridRow {
                            Text("Author").fontWeight(.medium)
                            Text("Phil Harvey")
                        }
                        GridRow {
                            Text("Copyright").fontWeight(.medium)
                            Text("Copyright 2003–2026, Phil Harvey")
                        }
                        GridRow {
                            Text("License").fontWeight(.medium)
                            Text("Perl Artistic License 1.0 or GNU GPL v1+")
                        }
                    }
                    .font(.callout)

                    Text("Reads and updates photo, RAW, and video capture metadata completely offline. Bundled unmodified under the Perl Artistic License 1.0.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 16) {
                        Link("ExifTool Website", destination: URL(string: "https://exiftool.org/")!)
                        Link("Perl Licenses", destination: URL(string: "https://dev.perl.org/licenses/")!)
                    }
                    .font(.callout)
                }

                Divider()

                // 2. Perl
                VStack(alignment: .leading, spacing: 10) {
                    Text("Perl 5 Runtime")
                        .font(.headline)

                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        GridRow {
                            Text("Bundled Runtime").fontWeight(.medium)
                            Text(ExifToolBundleLocator.locate(in: .main)?.usesBundledPerl == true
                                 ? "Standalone Perl 5.40.2 (arm64)"
                                 : "System Perl fallback")
                        }
                        GridRow {
                            Text("Copyright").fontWeight(.medium)
                            Text("Copyright 1987–2025, Larry Wall and the Perl 5 Porters")
                        }
                        GridRow {
                            Text("License").fontWeight(.medium)
                            Text("Perl Artistic License 1.0 or GNU GPL v1+")
                        }
                    }
                    .font(.callout)

                    Text("Bundled as a self-contained arm64 helper under the Perl Artistic License 1.0 so ExifTool runs without relying on macOS /usr/bin/perl.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 16) {
                        Link("Perl Website", destination: URL(string: "https://www.perl.org/")!)
                        Link("Artistic License 1.0", destination: URL(string: "https://dev.perl.org/licenses/artistic.html")!)
                    }
                    .font(.callout)
                }

                Divider()

                // 3. GeoNames
                VStack(alignment: .leading, spacing: 10) {
                    Text("GeoNames City Data")
                        .font(.headline)

                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        GridRow {
                            Text("Source").fontWeight(.medium)
                            Text("GeoNames cities15000 & countryInfo (modified subset)")
                        }
                        GridRow {
                            Text("License").fontWeight(.medium)
                            Text("Creative Commons Attribution 4.0 (CC BY 4.0)")
                        }
                    }
                    .font(.callout)

                    Text("Provides offline bilingual city and country search for capture time-zone selection. Historical time-zone and DST rules are supplied by macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 16) {
                        Link("GeoNames Website", destination: URL(string: "https://www.geonames.org/")!)
                        Link("CC BY 4.0 License", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                    }
                    .font(.callout)
                }
            }
            .padding(24)
        }
        .frame(width: 640, height: 600)
        .task {
            let loaded = await Task.detached(priority: .utility) {
                Self.bundledExifToolVersion()
            }.value
            exifToolVersion = loaded ?? "Unavailable"
        }
    }

    private nonisolated static func bundledExifToolVersion() -> String? {
        guard let exifTool = ExifToolBundleLocator.locate(in: .main) else {
            return nil
        }

        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = exifTool.perlExecutableURL
        process.arguments = [exifTool.executableURL.path, "-ver"]
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["PERL5LIB": exifTool.perl5Lib, "PERL_BADLANG": "0"]
        ) { _, bundledValue in bundledValue }
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let value = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        } catch {
            return nil
        }
    }
}
