import Foundation
import Darwin

/// Hardware-aware automatic concurrency tuning for Apple Silicon Macs (Base, Pro, Max, Ultra).
/// Reads only sandbox-safe sysctl hardware properties (chip brand, P-core count, total cores, RAM).
nonisolated struct HardwarePerformanceProfile: Equatable, Sendable {
    enum SiliconTier: String, Sendable {
        case base = "Base"
        case pro = "Pro"
        case max = "Max"
        case ultra = "Ultra"
    }

    let chipBrand: String
    let tier: SiliconTier
    let totalCores: Int
    let performanceCores: Int
    let physicalMemoryGB: Int

    let fastImageIOAnalysisWorkers: Int
    let exifToolAnalysisWorkers: Int
    let fileProcessingWorkers: Int
    let metadataWriteWorkers: Int
    let heicConversionWorkers: Int
    let avifConversionWorkers: Int

    func conversionWorkers(for format: EfficientImageFormat) -> Int {
        switch format {
        case .heic: return heicConversionWorkers
        case .avif: return avifConversionWorkers
        }
    }

    var summaryDescription: String {
        let chip = chipBrand.isEmpty ? "Apple Silicon (\(tier.rawValue))" : chipBrand
        return "Auto (\(chip), \(totalCores) cores / \(performanceCores)P, \(physicalMemoryGB) GB RAM)"
    }

    static func detect() -> HardwarePerformanceProfile {
        let totalCores = max(ProcessInfo.processInfo.activeProcessorCount, 1)
        let chipBrand = sysctlString("machdep.cpu.brand_string") ?? ""
        let perfCores = sysctlInt("hw.perflevel0.physicalcpu") ?? max(totalCores / 2, 1)
        let memoryGB = max(Int(round(Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0)), 1)
        return forHardware(
            chipBrand: chipBrand,
            totalCores: totalCores,
            performanceCores: perfCores,
            physicalMemoryGB: memoryGB
        )
    }

    static func forHardware(
        chipBrand: String,
        totalCores: Int,
        performanceCores: Int,
        physicalMemoryGB: Int
    ) -> HardwarePerformanceProfile {
        let cores = max(totalCores, 1)
        let pCores = min(max(performanceCores, 1), cores)
        let ramGB = max(physicalMemoryGB, 1)

        let lowered = chipBrand.lowercased()
        let tier: SiliconTier
        if lowered.contains("ultra") || pCores >= 16 {
            tier = .ultra
        } else if lowered.contains("max") || (pCores >= 10 && ramGB >= 32) {
            tier = .max
        } else if lowered.contains("pro") || pCores >= 6 {
            tier = .pro
        } else {
            tier = .base
        }

        // Stage 1: Fast native ImageIO header reads (very low RAM, scales with cores)
        let fastImageIO = min(max(cores, 4), 16)

        // Stage 1: Parallel ExifTool batch readers (~25 MB per bundled Perl worker)
        let rawExifRead: Int
        switch tier {
        case .base:  rawExifRead = min(max(pCores, 2), 4)
        case .pro:   rawExifRead = min(max(pCores, 4), 6)
        case .max:   rawExifRead = min(max(pCores, 4), 8)
        case .ultra: rawExifRead = min(max(pCores, 6), 8)
        }
        let exifReadRamCap = ramGB <= 8 ? 2 : (ramGB <= 16 ? 4 : 8)
        let exifToolAnalysis = min(min(rawExifRead, exifReadRamCap), cores)

        // Stage 2: APFS file move/copy (bounded to avoid directory lock contention)
        let fileProcessing = min(min(max(pCores, 4), 8), cores)

        // Stage 2: ExifTool metadata writes (CPU + I/O + ~30 MB per worker)
        let rawMetaWrite: Int
        switch tier {
        case .base:  rawMetaWrite = 4
        case .pro:   rawMetaWrite = min(max(pCores, 4), 8)
        case .max:   rawMetaWrite = min(max(pCores, 6), 10)
        case .ultra: rawMetaWrite = min(max(pCores, 8), 12)
        }
        let metaWriteRamCap = ramGB <= 8 ? 4 : (ramGB <= 18 ? 6 : 12)
        let metadataWrite = min(min(rawMetaWrite, metaWriteRamCap), cores)

        // Stage 3: HEIC encoding (scales with Media Engine count; capped by RAM for high-MP buffers)
        let rawHEIC: Int
        switch tier {
        case .base:  rawHEIC = ramGB >= 16 ? 6 : 4
        case .pro:   rawHEIC = min(max(pCores, 6), 8)
        case .max:   rawHEIC = min(max(pCores, 8), 12)
        case .ultra: rawHEIC = min(max(pCores, 12), 16)
        }
        let heicRamCap: Int
        if ramGB <= 8 {
            heicRamCap = 4
        } else if ramGB <= 18 {
            heicRamCap = 6
        } else if ramGB <= 36 {
            heicRamCap = 10
        } else {
            heicRamCap = 16
        }
        let heicWorkers = min(min(rawHEIC, heicRamCap), cores)

        // Stage 3: AVIF encoding (Apple's internal encoder is already multi-threaded per image;
        // keeping concurrency low prevents CPU thread oversubscription and improves throughput)
        let rawAVIF: Int
        switch tier {
        case .base:  rawAVIF = (cores <= 6 || ramGB <= 8) ? 1 : 2
        case .pro:   rawAVIF = 2
        case .max:   rawAVIF = 3
        case .ultra: rawAVIF = 4
        }
        let avifWorkers = min(rawAVIF, cores)

        return HardwarePerformanceProfile(
            chipBrand: chipBrand,
            tier: tier,
            totalCores: cores,
            performanceCores: pCores,
            physicalMemoryGB: ramGB,
            fastImageIOAnalysisWorkers: min(fastImageIO, cores),
            exifToolAnalysisWorkers: max(exifToolAnalysis, 1),
            fileProcessingWorkers: max(fileProcessing, 1),
            metadataWriteWorkers: max(metadataWrite, 1),
            heicConversionWorkers: max(heicWorkers, 1),
            avifConversionWorkers: max(avifWorkers, 1)
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
    }
}

/// Concurrent file tasks, not CPU affinity or reserved cores.
nonisolated enum WorkerConcurrency {
    static let defaultCount = 4

    static func limit(_ requested: Int,
                      activeProcessorCount: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int {
        min(max(requested, 1), max(activeProcessorCount, 1))
    }

    /// Keep unfinished/non-integer edits visible so the UI can disable Start.
    /// Integer edits (including pasted values and overflow) clamp immediately.
    static func normalizedInput(_ text: String,
                                activeProcessorCount: Int = ProcessInfo.processInfo.activeProcessorCount) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = Int(trimmed) {
            return String(limit(number, activeProcessorCount: activeProcessorCount))
        }
        let digits = trimmed.hasPrefix("-") || trimmed.hasPrefix("+") ? String(trimmed.dropFirst()) : trimmed
        if !digits.isEmpty && digits.utf8.allSatisfy({ (48...57).contains($0) }) {
            return trimmed.hasPrefix("-") ? "1" : String(max(activeProcessorCount, 1))
        }
        return text
    }

    static func validatedCount(_ text: String,
                               activeProcessorCount: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int? {
        guard let number = Int(text), (1...max(activeProcessorCount, 1)).contains(number) else { return nil }
        return number
    }
}

/// The visible count and fill ratio always describe the same completed work.
struct FileWorkProgress {
    let completed: Int
    let total: Int

    init(completed: Int = 0, total: Int = 0) {
        self.total = max(total, 0)
        self.completed = min(max(completed, 0), self.total)
    }

    var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }
    var countText: String { "\(completed)/\(total)" }
}

final class WorkCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func check() throws {
        if isCancelled {
            throw WorkCancellationError.cancelled
        }
    }
}

enum WorkCancellationError: LocalizedError {
    case cancelled
    case afterFileProcessing

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Task cancelled by the user before any files were changed."
        case .afterFileProcessing:
            return "Renaming and sorting had already finished when cancellation was requested. Those results were kept; HEIC/AVIF conversion did not begin."
        }
    }
}

enum EfficientImageFormat: String, CaseIterable, Identifiable {
    case heic
    case avif

    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }
    var typeIdentifier: String {
        switch self {
        case .heic: return "public.heic"
        case .avif: return "public.avif"
        }
    }
    var folderName: String { displayName }
    var fileExtension: String { rawValue }
    var targetMediaKind: MediaKind {
        switch self {
        case .heic: return .heic
        case .avif: return .avif
        }
    }
}

enum MediaKind: String, Codable, CaseIterable {
    case jpeg
    case heic
    case avif
    case png
    case tiff
    case webp
    case gif
    case jxl
    case bmp
    case raw
    case video

    var isStillImage: Bool {
        self != .raw && self != .video
    }

    var isImage: Bool {
        self != .video
    }

    var classificationFolderName: String {
        switch self {
        case .jpeg: return "JPG"
        case .heic: return "HEIC"
        case .avif: return "AVIF"
        case .png: return "PNG"
        case .tiff: return "TIFF"
        case .webp: return "WEBP"
        case .gif: return "GIF"
        case .jxl: return "JXL"
        case .bmp: return "BMP"
        case .raw: return "RAW"
        case .video: return "VIDEO"
        }
    }

    /// Lower value means higher fidelity when selecting one conversion source from a multi-image shot.
    var conversionSourcePriority: Int {
        switch self {
        case .tiff: return 0
        case .png: return 1
        case .jxl: return 2
        case .jpeg: return 3
        case .heic: return 4
        case .avif: return 5
        case .webp: return 6
        case .bmp: return 7
        case .gif: return 8
        case .raw: return 9
        case .video: return 10
        }
    }
}

/// Shared bundled ExifTool executable and Perl runtime locator.
nonisolated enum ExifToolBundleLocator {
    struct Locations {
        let executableURL: URL
        let libraryURL: URL
        let perlExecutableURL: URL
        let perlLibraryURL: URL?

        var perl5Lib: String {
            if let perlLibraryURL {
                return "\(libraryURL.path):\(perlLibraryURL.path)"
            }
            return libraryURL.path
        }

        var usesBundledPerl: Bool {
            perlLibraryURL != nil
        }
    }

    static func locate(in bundle: Bundle = .main, fileManager: FileManager = .default) -> Locations? {
        guard let executableURL = bundle.url(
            forResource: "exiftool",
            withExtension: nil,
            subdirectory: "ExifTool"
        ) else {
            return nil
        }
        let libraryURL = executableURL
            .deletingLastPathComponent()
            .appendingPathComponent("lib", isDirectory: true)
        guard fileManager.fileExists(atPath: libraryURL.path) else {
            return nil
        }

        // Prefer Photomuri's bundled standalone arm64 Perl runtime (Contents/MacOS/photomuri-perl
        // + Contents/Resources/Perl/lib) so the app never depends on macOS /usr/bin/perl.
        // Note: Contents/MacOS/photomuri-perl is signed with com.apple.security.inherit=true for
        // Mac App Store App Sandbox compliance; macOS only permits spawning an inherit-entitled
        // helper from a sandboxed parent (APP_SANDBOX_CONTAINER_ID set). Unsandboxed standalone
        // CLI test binaries may override via PHOTOMURI_PERL_EXECUTABLE (e.g. Helpers/photomuri-perl)
        // or fall back to /usr/bin/perl.
        let bundledPerlLibURL = bundle.url(
            forResource: "lib",
            withExtension: nil,
            subdirectory: "Perl"
        )
        let env = ProcessInfo.processInfo.environment
        if let overridePath = env["PHOTOMURI_PERL_EXECUTABLE"],
           !overridePath.isEmpty,
           let bundledPerlLibURL,
           fileManager.isExecutableFile(atPath: overridePath),
           fileManager.fileExists(atPath: bundledPerlLibURL.path) {
            return Locations(
                executableURL: executableURL,
                libraryURL: libraryURL,
                perlExecutableURL: URL(fileURLWithPath: overridePath),
                perlLibraryURL: bundledPerlLibURL
            )
        }

        let isSandboxedProcess = env["APP_SANDBOX_CONTAINER_ID"] != nil
        let bundledPerlURL = bundle.url(forAuxiliaryExecutable: "photomuri-perl")
        if isSandboxedProcess,
           let bundledPerlURL,
           let bundledPerlLibURL,
           fileManager.isExecutableFile(atPath: bundledPerlURL.path),
           fileManager.fileExists(atPath: bundledPerlLibURL.path) {
            return Locations(
                executableURL: executableURL,
                libraryURL: libraryURL,
                perlExecutableURL: bundledPerlURL,
                perlLibraryURL: bundledPerlLibURL
            )
        }

        // Fallback for unsandboxed standalone CLI test harnesses.
        return Locations(
            executableURL: executableURL,
            libraryURL: libraryURL,
            perlExecutableURL: URL(fileURLWithPath: "/usr/bin/perl"),
            perlLibraryURL: nil
        )
    }
}

/// Consistent case- and canonical-normalization key matching macOS APFS
/// case-insensitive filename semantics without stripping distinct diacritics.
nonisolated enum MediaPathKey {
    static func normalized(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func normalizedStem(_ stem: String) -> String {
        stem.precomposedStringWithCanonicalMapping.lowercased()
    }
}

/// Time-zone-independent local wall-clock capture time (YYYY-MM-DD HH:mm:ss.nnn).
/// Avoids Foundation DateFormatter / Mac-local-DST gaps (e.g. spring-forward hours)
/// when representing capture-location wall-clock timestamps.
nonisolated struct WallClockDateTime: Hashable, Codable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int
    let hour: Int
    let minute: Int
    let second: Int
    let nanosecond: Int

    init(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int,
        nanosecond: Int = 0
    ) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
        self.nanosecond = nanosecond
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        if lhs.day != rhs.day { return lhs.day < rhs.day }
        if lhs.hour != rhs.hour { return lhs.hour < rhs.hour }
        if lhs.minute != rhs.minute { return lhs.minute < rhs.minute }
        if lhs.second != rhs.second { return lhs.second < rhs.second }
        return lhs.nanosecond < rhs.nanosecond
    }

    var dateComponents: DateComponents {
        DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second,
            nanosecond: nanosecond
        )
    }

    var formattedDisplay: String {
        String(format: "%04d-%02d-%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
    }

    var exifString: String {
        String(format: "%04d:%02d:%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
    }

    func isoString(offset: String) -> String {
        String(format: "%04d:%02d:%02d %02d:%02d:%02d%@", year, month, day, hour, minute, second, offset)
    }

    /// Converts this wall-clock time to a Date in the given calendar's time zone,
    /// falling back to UTC if the calendar has a DST spring-forward gap at this hour.
    func date(in calendar: Calendar) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = calendar.timeZone
        if let date = cal.date(from: dateComponents) {
            return date
        }
        return utcDate
    }

    /// Exact UTC-epoch representation (never affected by DST gaps or folds).
    var utcDate: Date {
        var cal = Self.utcCalendar
        cal.timeZone = Self.utcTimeZone
        return cal.date(from: dateComponents) ?? Date(timeIntervalSince1970: 0)
    }

    /// Adds a time interval strictly in calendar wall-clock arithmetic (DST-free).
    func addingSeconds(_ seconds: Int) -> WallClockDateTime {
        let shifted = utcDate.addingTimeInterval(TimeInterval(seconds))
        return WallClockDateTime(from: shifted, timeZone: Self.utcTimeZone)
    }

    /// Interprets this wall-clock time as an absolute instant at `sourceOffsetSeconds`.
    func absoluteDate(sourceOffsetSeconds: Int) -> Date? {
        guard let zone = TimeZone(secondsFromGMT: sourceOffsetSeconds) else { return nil }
        var cal = Self.utcCalendar
        cal.timeZone = zone
        return cal.date(from: dateComponents)
    }

    init(from date: Date, timeZone: TimeZone) {
        var cal = Self.utcCalendar
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        self.init(
            year: c.year ?? 1970,
            month: c.month ?? 1,
            day: c.day ?? 1,
            hour: c.hour ?? 0,
            minute: c.minute ?? 0,
            second: c.second ?? 0,
            nanosecond: c.nanosecond ?? 0
        )
    }

    /// Fast, zero-DateFormatter ASCII parser for EXIF and ISO-8601 date strings:
    /// `YYYY:MM:DD HH:mm:ss[.frac][offset]` or `YYYY-MM-DD[T ]HH:mm:ss[.frac][offset]`.
    static func parse(_ raw: String) -> WallClockDateTime? {
        let bytes = Array(raw.utf8)
        let n = bytes.count
        guard n >= 19 else { return nil }

        func digit(_ index: Int) -> Int? {
            let b = bytes[index]
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }
        func parse2(_ i: Int) -> Int? {
            guard let a = digit(i), let b = digit(i + 1) else { return nil }
            return a * 10 + b
        }
        func parse4(_ i: Int) -> Int? {
            guard let hi = parse2(i), let lo = parse2(i + 2) else { return nil }
            return hi * 100 + lo
        }

        let dateSep = bytes[4]
        guard (dateSep == 58 || dateSep == 45), // ':' or '-'
              bytes[7] == dateSep else { return nil }
        let midSep = bytes[10]
        guard midSep == 32 || midSep == 84 else { return nil } // ' ' or 'T'
        guard bytes[13] == 58 && bytes[16] == 58 else { return nil } // ':'

        guard let year = parse4(0),
              let month = parse2(5), (1...12).contains(month),
              let day = parse2(8), day >= 1, day <= daysInMonth(year: year, month: month),
              let hour = parse2(11), (0...23).contains(hour),
              let minute = parse2(14), (0...59).contains(minute),
              let second = parse2(17), (0...59).contains(second) else {
            return nil
        }

        var cursor = 19
        var nanosecond = 0
        if cursor < n && bytes[cursor] == 46 { // '.'
            cursor += 1
            let fracStart = cursor
            var scale = 100_000_000
            while cursor < n, let d = digit(cursor) {
                if scale > 0 {
                    nanosecond += d * scale
                    scale /= 10
                }
                cursor += 1
            }
            guard cursor > fracStart else { return nil }
        }

        // Validate optional timezone suffix (Z, +HHMM, -HHMM, +HH:MM, -HH:MM)
        if cursor < n {
            let b = bytes[cursor]
            if b == 90 { // 'Z'
                guard cursor + 1 == n else { return nil }
            } else if b == 43 || b == 45 { // '+' or '-'
                let rem = n - cursor
                if rem == 5 {
                    guard let h = parse2(cursor + 1), (0...23).contains(h),
                          let m = parse2(cursor + 3), (0...59).contains(m) else { return nil }
                } else if rem == 6 && bytes[cursor + 3] == 58 {
                    guard let h = parse2(cursor + 1), (0...23).contains(h),
                          let m = parse2(cursor + 4), (0...59).contains(m) else { return nil }
                } else {
                    return nil
                }
            } else {
                return nil
            }
        }

        return WallClockDateTime(
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second,
            nanosecond: nanosecond
        )
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        default: return 0
        }
    }

    private static let utcTimeZone = TimeZone(secondsFromGMT: 0)!
    private static let utcCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US_POSIX")
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }()
}

struct MediaItem: Identifiable, Hashable {
    let id: UUID
    let sourceURL: URL
    let originalStem: String
    let fileExtension: String
    let kind: MediaKind
    let captureDate: Date
    let captureWallClock: WallClockDateTime?
    let captureDateDetails: String
    /// Absolute capture instant, when the original metadata contains an offset.
    /// Retains which occurrence of a repeated DST wall-clock hour was captured.
    let captureInstant: Date?

    init(
        id: UUID = UUID(),
        sourceURL: URL,
        originalStem: String,
        fileExtension: String,
        kind: MediaKind,
        captureDate: Date,
        captureWallClock: WallClockDateTime? = nil,
        captureDateDetails: String = "",
        captureInstant: Date? = nil
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.originalStem = originalStem
        self.fileExtension = fileExtension
        self.kind = kind
        self.captureDate = captureDate
        self.captureWallClock = captureWallClock
        self.captureDateDetails = captureDateDetails
        self.captureInstant = captureInstant
    }
}

/// 같은 원본 stem을 가진 이미지/RAW 등의 묶음입니다.
/// 시퀀스 번호는 파일이 아니라 이 Shot 단위로 증가합니다.
struct MediaShot: Identifiable, Hashable {
    let id: String
    let originalStem: String
    let captureDate: Date
    let captureWallClock: WallClockDateTime?
    let sequenceIndex: Int
    let items: [MediaItem]

    init(
        id: String,
        originalStem: String,
        captureDate: Date,
        captureWallClock: WallClockDateTime? = nil,
        sequenceIndex: Int,
        items: [MediaItem]
    ) {
        self.id = id
        self.originalStem = originalStem
        self.captureDate = captureDate
        self.captureWallClock = captureWallClock
        self.sequenceIndex = sequenceIndex
        self.items = items
    }

    /// Selects a single conversion source for this shot, or nil if the shot
    /// should be skipped (e.g., already has the target format, RAW-only, video-only,
    /// or no JPEG when convertOnlyJPEG is enabled).
    func conversionCandidate(
        for format: EfficientImageFormat,
        convertOnlyJPEG: Bool
    ) -> MediaItem? {
        let targetKind = format.targetMediaKind
        // If this shot already has an image in the target format, skip converting
        // to avoid destination collisions and generational re-encoding.
        if items.contains(where: { $0.kind == targetKind }) {
            return nil
        }

        let eligible: [MediaItem]
        if convertOnlyJPEG {
            eligible = items.filter { $0.kind == .jpeg }
        } else {
            eligible = items.filter { $0.kind.isStillImage && $0.kind != targetKind }
        }

        return eligible.sorted { left, right in
            if left.kind.conversionSourcePriority != right.kind.conversionSourcePriority {
                return left.kind.conversionSourcePriority < right.kind.conversionSourcePriority
            }
            return left.sourceURL.lastPathComponent
                .localizedStandardCompare(right.sourceURL.lastPathComponent) == .orderedAscending
        }.first
    }
}

struct RenamePlanItem: Identifiable, Hashable {
    let id: UUID
    let mediaItem: MediaItem
    let shotID: String
    let sequenceIndex: Int
    let destinationURL: URL
    let shouldRename: Bool

    init(
        id: UUID = UUID(),
        mediaItem: MediaItem,
        shotID: String,
        sequenceIndex: Int,
        destinationURL: URL,
        shouldRename: Bool
    ) {
        self.id = id
        self.mediaItem = mediaItem
        self.shotID = shotID
        self.sequenceIndex = sequenceIndex
        self.destinationURL = destinationURL
        self.shouldRename = shouldRename
    }
}

struct RenameCollision: Identifiable, Hashable {
    let id: UUID
    let destinationURL: URL
    let sourceURLs: [URL]
    let reason: String

    init(
        id: UUID = UUID(),
        destinationURL: URL,
        sourceURLs: [URL],
        reason: String
    ) {
        self.id = id
        self.destinationURL = destinationURL
        self.sourceURLs = sourceURLs
        self.reason = reason
    }
}

struct CaptureTimeZoneSummary: Identifiable, Hashable {
    let offsetSeconds: Int?
    let imageCount: Int
    let videoCount: Int

    var id: String {
        offsetSeconds.map(String.init) ?? "unknown"
    }

    var fileCount: Int {
        imageCount + videoCount
    }
}

struct MetadataReadWarning: Identifiable, Hashable {
    let id: UUID
    let sourceURL: URL
    let cameraName: String?
    let message: String

    init(
        id: UUID = UUID(),
        sourceURL: URL,
        cameraName: String? = nil,
        message: String
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.cameraName = cameraName
        self.message = message
    }
}

enum StageOneAnalysisPhase: Equatable, Sendable {
    case checkingFiles, readingMetadata, planning
}

struct StageOneAnalysisObserver {
    let phaseChanged: (StageOneAnalysisPhase) -> Void
    init(_ phaseChanged: @escaping (StageOneAnalysisPhase) -> Void) {
        self.phaseChanged = phaseChanged
    }
}

/// Immutable, in-memory, per-workflow data. No pixels or persistent cache.
/// Raw tag provenance is retained so Nikon/DST/video interpretation is identical
/// whether the user selects a time zone before or after the first metadata read.
final class StageOneMetadataSnapshot {
    let folderPath: String
    let bundlePath: String
    let calendar: Calendar
    let filePaths: [String]
    let fingerprints: [String: [Int64]]
    let records: [[String: Any]]
    let readWarnings: [MetadataReadWarning]
    let exifToolVersion: String?
    let fallbackItems: [String: MediaItem]
    let parsedWallClocks: [String: WallClockDateTime]
    let unparseableDates: Set<String>

    init(folderPath: String, bundlePath: String, calendar: Calendar,
         filePaths: [String], fingerprints: [String: [Int64]], records: [[String: Any]],
         readWarnings: [MetadataReadWarning], exifToolVersion: String?, fallbackItems: [String: MediaItem],
         parsedWallClocks: [String: WallClockDateTime], unparseableDates: Set<String>) {
        self.folderPath = folderPath
        self.bundlePath = bundlePath
        self.calendar = calendar
        self.filePaths = filePaths
        self.fingerprints = fingerprints
        self.records = records
        self.readWarnings = readWarnings
        self.exifToolVersion = exifToolVersion
        self.fallbackItems = fallbackItems
        self.parsedWallClocks = parsedWallClocks
        self.unparseableDates = unparseableDates
    }
}

struct StageOneResult {
    let mediaItems: [MediaItem]
    let shots: [MediaShot]
    let renamePlan: [RenamePlanItem]
    let collisions: [RenameCollision]
    let timeZoneSummaries: [CaptureTimeZoneSummary]
    let metadataWarnings: [MetadataReadWarning]
    let exifToolVersion: String?
    /// nil이면 카메라에 기록된 시간대를 그대로 사용합니다.
    /// 값이 있으면 Stage 2에서 처리본 메타데이터도 이 IANA 시간대로 갱신합니다.
    let timeZoneOverrideIdentifier: String?
    let applyDaylightSavingTime: Bool
    /// Released by the UI when the workflow finishes/cancels.
    var metadataSnapshot: StageOneMetadataSnapshot?
    let reusedMetadata: Bool
    let workFolderURL: URL?
    let sortIntoSubfolders: Bool
    let ignoredFileCount: Int
    let ignoredExtensions: [String]

    init(
        mediaItems: [MediaItem],
        shots: [MediaShot],
        renamePlan: [RenamePlanItem],
        collisions: [RenameCollision],
        timeZoneSummaries: [CaptureTimeZoneSummary],
        metadataWarnings: [MetadataReadWarning] = [],
        exifToolVersion: String? = nil,
        timeZoneOverrideIdentifier: String?,
        applyDaylightSavingTime: Bool = true,
        metadataSnapshot: StageOneMetadataSnapshot? = nil,
        reusedMetadata: Bool = false,
        workFolderURL: URL? = nil,
        sortIntoSubfolders: Bool = true,
        ignoredFileCount: Int = 0,
        ignoredExtensions: [String] = []
    ) {
        self.mediaItems = mediaItems
        self.shots = shots
        self.renamePlan = renamePlan
        self.collisions = collisions
        self.timeZoneSummaries = timeZoneSummaries
        self.metadataWarnings = metadataWarnings
        self.exifToolVersion = exifToolVersion
        self.timeZoneOverrideIdentifier = timeZoneOverrideIdentifier
        self.applyDaylightSavingTime = applyDaylightSavingTime
        self.metadataSnapshot = metadataSnapshot
        self.reusedMetadata = reusedMetadata
        self.workFolderURL = workFolderURL
        self.sortIntoSubfolders = sortIntoSubfolders
        self.ignoredFileCount = ignoredFileCount
        self.ignoredExtensions = ignoredExtensions
    }

    var canContinue: Bool {
        collisions.isEmpty
    }

    var renameCount: Int {
        renamePlan.filter(\.shouldRename).count
    }

    var skippedRenameCount: Int {
        renamePlan.count - renameCount
    }
}

enum StageOneAnalyzerError: LocalizedError {
    case folderDoesNotExist
    case selectedURLIsNotFolder
    case cannotReadFolder(String)

    var errorDescription: String? {
        switch self {
        case .folderDoesNotExist:
            return "The selected folder could not be found."
        case .selectedURLIsNotFolder:
            return "The selected item is not a folder."
        case .cannotReadFolder(let message):
            return "Cannot read the folder: \(message)"
        }
    }
}

// MARK: - Post-Task Restore (Session Undo)

nonisolated struct StageTwoUndoRecord: Sendable {
    struct MovePair: Sendable {
        let source: URL
        let destination: URL
    }

    struct BackupPair: Sendable {
        let original: URL
        let backup: URL
    }

    let createdFiles: [URL]
    let movedPairs: [MovePair]
    let restoredFromBackup: [BackupPair]
    let createdDirectories: [URL]
    let backupDirectory: URL?

    var hasChanges: Bool {
        !createdFiles.isEmpty
            || !movedPairs.isEmpty
            || !restoredFromBackup.isEmpty
            || !createdDirectories.isEmpty
    }
}

nonisolated struct StageThreeUndoRecord: Sendable {
    let createdFiles: [URL]
    let createdDirectories: [URL]

    var hasChanges: Bool {
        !createdFiles.isEmpty || !createdDirectories.isEmpty
    }
}

nonisolated struct WorkRestoreResult: Sendable {
    let restoredFileCount: Int
    let removedFileCount: Int
    let removedDirectoryCount: Int
}

nonisolated enum WorkRestoreError: LocalizedError, Sendable {
    case nothingToRestore
    case missingOutputFile(String)
    case missingBackupFile(String)
    case destinationOccupied(String)
    case restoreFailed(String)

    var errorDescription: String? {
        switch self {
        case .nothingToRestore:
            return "There are no changes to restore."
        case .missingOutputFile(let filename):
            return "Cannot restore because an output file was moved or removed outside Photomuri: \(filename)"
        case .missingBackupFile(let filename):
            return "Cannot restore because the temporary original backup is no longer available: \(filename)"
        case .destinationOccupied(let filename):
            return "Cannot restore because another file now exists at the original location: \(filename)"
        case .restoreFailed(let detail):
            return "Some files could not be restored: \(detail)"
        }
    }
}

/// Tracks active temporary backup folders so they are always removed on Done,
/// window close, or application termination (⌘Q).
nonisolated final class WorkRestoreCleanupRegistry: @unchecked Sendable {
    static let shared = WorkRestoreCleanupRegistry()
    private let lock = NSLock()
    private var backupDirectories: Set<URL> = []

    func register(_ directory: URL) {
        lock.lock()
        backupDirectories.insert(directory)
        lock.unlock()
    }

    func unregister(_ directory: URL) {
        lock.lock()
        backupDirectories.remove(directory)
        lock.unlock()
    }

    func cleanupAll(fileManager: FileManager = .default) {
        lock.lock()
        let dirs = backupDirectories
        backupDirectories.removeAll()
        lock.unlock()
        for dir in dirs where fileManager.fileExists(atPath: dir.path) {
            try? fileManager.removeItem(at: dir)
        }
    }
}

nonisolated struct WorkRestoreSession: Sendable {
    var stageTwo: StageTwoUndoRecord?
    var stageThree: StageThreeUndoRecord?

    init(stageTwo: StageTwoUndoRecord? = nil, stageThree: StageThreeUndoRecord? = nil) {
        self.stageTwo = stageTwo
        self.stageThree = stageThree
    }

    var hasRestorableChanges: Bool {
        (stageTwo?.hasChanges == true) || (stageThree?.hasChanges == true)
    }

    var hasBackupFiles: Bool {
        stageTwo?.backupDirectory != nil
    }

    func registerBackup() {
        if let dir = stageTwo?.backupDirectory {
            WorkRestoreCleanupRegistry.shared.register(dir)
        }
    }

    func discard(fileManager: FileManager = .default) {
        guard let dir = stageTwo?.backupDirectory else { return }
        WorkRestoreCleanupRegistry.shared.unregister(dir)
        if fileManager.fileExists(atPath: dir.path) {
            try? fileManager.removeItem(at: dir)
        }
    }

    func restore(fileManager: FileManager = .default) throws -> WorkRestoreResult {
        guard hasRestorableChanges else {
            throw WorkRestoreError.nothingToRestore
        }

        let stageThreeFiles = stageThree?.createdFiles ?? []
        let stageTwoFiles = stageTwo?.createdFiles ?? []
        let movedPairs = stageTwo?.movedPairs ?? []
        let backupPairs = stageTwo?.restoredFromBackup ?? []

        // 1. Preflight safety checks before touching disk.
        let pathsToDelete = Set(
            (stageThreeFiles + stageTwoFiles).map { MediaPathKey.normalized($0) }
        )
        let moveDestinationKeys = Set(
            movedPairs.map { MediaPathKey.normalized($0.destination) }
        )

        for pair in movedPairs {
            guard fileManager.fileExists(atPath: pair.destination.path) else {
                throw WorkRestoreError.missingOutputFile(pair.destination.lastPathComponent)
            }
            let sourceKey = MediaPathKey.normalized(pair.source)
            if fileManager.fileExists(atPath: pair.source.path),
               !pathsToDelete.contains(sourceKey),
               !moveDestinationKeys.contains(sourceKey) {
                throw WorkRestoreError.destinationOccupied(pair.source.lastPathComponent)
            }
        }

        for pair in backupPairs {
            guard fileManager.fileExists(atPath: pair.backup.path) else {
                throw WorkRestoreError.missingBackupFile(pair.original.lastPathComponent)
            }
            let originalKey = MediaPathKey.normalized(pair.original)
            if fileManager.fileExists(atPath: pair.original.path),
               !pathsToDelete.contains(originalKey),
               !moveDestinationKeys.contains(originalKey) {
                throw WorkRestoreError.destinationOccupied(pair.original.lastPathComponent)
            }
        }

        var errors: [String] = []
        var removedFileCount = 0
        var restoredFileCount = 0
        var removedDirectoryCount = 0

        // 2. Delete newly generated files (Stage 3 outputs first, then Stage 2 copies/sidecars/modified copies).
        var deletedKeys = Set<String>()
        for url in stageThreeFiles + stageTwoFiles {
            let key = MediaPathKey.normalized(url)
            guard deletedKeys.insert(key).inserted else { continue }
            guard fileManager.fileExists(atPath: url.path) else { continue }
            do {
                try fileManager.removeItem(at: url)
                removedFileCount += 1
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        // 3. Revert moved/renamed files back to their original paths.
        if !movedPairs.isEmpty {
            let sourceKeys = Set(movedPairs.map { MediaPathKey.normalized($0.source) })
            let hasOverlap = movedPairs.contains { sourceKeys.contains(MediaPathKey.normalized($0.destination)) }
            if hasOverlap {
                var staged: [(temp: URL, original: URL)] = []
                staged.reserveCapacity(movedPairs.count)
                for pair in movedPairs {
                    let temp = makeRestoreTemporaryURL(beside: pair.destination, fileManager: fileManager)
                    do {
                        try fileManager.moveItem(at: pair.destination, to: temp)
                        staged.append((temp: temp, original: pair.source))
                    } catch {
                        errors.append("\(pair.destination.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                for entry in staged {
                    do {
                        try fileManager.moveItem(at: entry.temp, to: entry.original)
                        restoredFileCount += 1
                    } catch {
                        errors.append("\(entry.original.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            } else {
                for pair in movedPairs.reversed() {
                    do {
                        try fileManager.moveItem(at: pair.destination, to: pair.source)
                        restoredFileCount += 1
                    } catch {
                        errors.append("\(pair.destination.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
        }

        // 4. Restore untouched originals from temporary undo backup directory.
        for pair in backupPairs {
            do {
                try fileManager.moveItem(at: pair.backup, to: pair.original)
                restoredFileCount += 1
            } catch {
                errors.append("\(pair.original.lastPathComponent): \(error.localizedDescription)")
            }
        }

        // 5. Remove the temporary backup folder once backups have been restored.
        if let backupDir = stageTwo?.backupDirectory, errors.isEmpty {
            WorkRestoreCleanupRegistry.shared.unregister(backupDir)
            if fileManager.fileExists(atPath: backupDir.path) {
                try? fileManager.removeItem(at: backupDir)
            }
        }

        // 6. Remove only directories newly created during this task if they are now empty
        // (ignoring Finder's .DS_Store created if the user opened the output folder).
        let allDirs = (stageThree?.createdDirectories ?? []) + (stageTwo?.createdDirectories ?? [])
        var seenDirKeys = Set<String>()
        let uniqueDirs = allDirs
            .filter { seenDirKeys.insert(MediaPathKey.normalized($0)).inserted }
            .sorted { $0.path.count > $1.path.count }

        for dir in uniqueDirs where fileManager.fileExists(atPath: dir.path) {
            guard let contents = try? fileManager.contentsOfDirectory(atPath: dir.path) else {
                continue
            }
            if contents.isEmpty {
                if (try? fileManager.removeItem(at: dir)) != nil {
                    removedDirectoryCount += 1
                }
            } else if contents == [".DS_Store"] {
                let dsStore = dir.appendingPathComponent(".DS_Store")
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: dsStore.path, isDirectory: &isDir), !isDir.boolValue {
                    try? fileManager.removeItem(at: dsStore)
                    if (try? fileManager.removeItem(at: dir)) != nil {
                        removedDirectoryCount += 1
                    }
                }
            }
        }

        if !errors.isEmpty {
            throw WorkRestoreError.restoreFailed(errors.joined(separator: " / "))
        }

        return WorkRestoreResult(
            restoredFileCount: restoredFileCount,
            removedFileCount: removedFileCount,
            removedDirectoryCount: removedDirectoryCount
        )
    }

    private func makeRestoreTemporaryURL(beside url: URL, fileManager: FileManager) -> URL {
        let folder = url.deletingLastPathComponent()
        let ext = url.pathExtension
        while true {
            let name = ext.isEmpty
                ? ".photomuri-restore-\(UUID().uuidString)"
                : ".photomuri-restore-\(UUID().uuidString).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
    }
}
