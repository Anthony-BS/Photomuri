import Foundation

@main
struct PresetStoreTests {
    @MainActor
    static func main() throws {
        let suite = "Photomuri.PresetTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let zone = TimeZone(identifier: "Asia/Seoul")!
        let store = PresetStore(defaults: defaults, timeZone: zone)
        let initial = PresetSettings.defaults(timeZone: zone)
        assert(!initial.preserveOriginals && initial.quality == "85")
        assert(initial.renameTemplate == "YYMMDD_hhmmss [original]" && initial.efficientImageFormat == "heic")
        assert(store.all.count == 1 && store.all[0].isDefault)
        assert(store.matchingID(for: initial, preferredID: "") == SettingsPreset.defaultID)
        print("PASS: fresh settings match immutable Default")

        let first = try store.saveNew(name: "  여행  ", settings: initial)
        assert(store.saved[0].name == "여행")
        assert(store.matchingID(for: initial, preferredID: first) == first)
        var edited = initial
        edited.quality = "91"
        edited.renameTemplate = #"YYMMDD_[s5]_"abc""#
        edited.efficientImageFormat = "avif"
        edited.preserveOriginals = true
        edited.reviewTimeZone = false
        edited.updateCaptureMetadata = false
        edited.timeZoneIdentifier = "Europe/Lisbon"
        edited.renameFiles = false
        edited.createEfficientVersion = false
        assert(store.matchingID(for: edited, preferredID: first).isEmpty)
        try store.update(id: first, name: "여행", settings: edited)
        assert(store.matchingID(for: edited, preferredID: first) == first)
        let second = try store.saveNew(name: "여행 복사", settings: edited)
        assert(store.saved.count == 2)
        assert(store.matchingID(for: edited, preferredID: second) == second)
        print("PASS: create, same-settings copy, blank dirty menu, overwrite, all option fields")

        try store.rename(id: first, name: "유럽 여행")
        assert(store.saved[0].name == "유럽 여행" && store.saved[0].settings == edited)
        let reloaded = PresetStore(defaults: defaults, timeZone: zone)
        assert(reloaded.saved == store.saved)
        assert(reloaded.matchingID(for: edited, preferredID: second) == second)
        var unsaved = edited
        unsaved.quality = "42"
        assert(reloaded.matchingID(for: unsaved, preferredID: second).isEmpty)
        print("PASS: rename retains settings, reload retains presets, unsaved settings show blank")

        for action in [
            { try store.delete(id: SettingsPreset.defaultID) },
            { try store.rename(id: SettingsPreset.defaultID, name: "Changed") },
            { try store.update(id: SettingsPreset.defaultID, name: "Changed", settings: edited) }
        ] {
            do { try action(); fatalError("Default mutated") }
            catch PresetError.protectedDefault {}
        }
        do { _ = try store.saveNew(name: "DEFAULT", settings: initial); fatalError("reserved name accepted") }
        catch PresetError.duplicateName {}
        do { _ = try store.saveNew(name: "  ", settings: initial); fatalError("empty name accepted") }
        catch PresetError.emptyName {}
        do { try store.rename(id: first, name: "여행 복사"); fatalError("duplicate accepted") }
        catch PresetError.duplicateName {}
        try store.delete(id: second)
        try store.delete(id: first)
        assert(store.saved.isEmpty && store.all.count == 1)
        assert(store.matchingID(for: edited, preferredID: first).isEmpty)
        assert(PresetStore(defaults: defaults, timeZone: zone).saved.isEmpty)
        print("PASS: protected Default, duplicate/empty validation, deletion, stale selection")

        // Older presets contain an obsolete backup option. Codable must ignore
        // that unknown key, keeping every remaining setting and preferred ID.
        let legacyID = "legacy-preset"
        for removedValue in [true, false] {
            var oldSettings = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edited)) as! [String: Any]
            oldSettings["failSafe"] = removedValue
            let oldPresets: [[String: Any]] = [["id": legacyID, "name": "Existing Preset", "settings": oldSettings]]
            defaults.set(try JSONSerialization.data(withJSONObject: oldPresets), forKey: "settings.presets.v1")
            let migrated = PresetStore(defaults: defaults, timeZone: zone)
            assert(migrated.storageError == nil && migrated.saved.count == 1)
            assert(migrated.saved[0].settings == edited)
            assert(migrated.matchingID(for: edited, preferredID: legacyID) == legacyID)
            try migrated.update(id: legacyID, name: "Existing Preset", settings: edited)
            let rewritten = try JSONSerialization.jsonObject(with: defaults.data(forKey: "settings.presets.v1")!) as! [[String: Any]]
            assert((rewritten[0]["settings"] as! [String: Any])["failSafe"] == nil)
        }
        print("PASS: old presets retain remaining settings and selection; rewritten data excludes removed option")

        var legacyPerformanceJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edited)) as! [String: Any]
        legacyPerformanceJSON["renameWorkers"] = 2
        legacyPerformanceJSON["conversionWorkers"] = 7
        legacyPerformanceJSON["performanceMode"] = "boost"
        let decodedLegacy = try JSONDecoder().decode(PresetSettings.self, from: JSONSerialization.data(withJSONObject: legacyPerformanceJSON))
        assert(decodedLegacy == edited)
        let rewrittenLegacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(decodedLegacy)) as! [String: Any]
        assert(rewrittenLegacy["performanceMode"] == nil)
        assert(rewrittenLegacy["renameWorkers"] == nil)
        assert(rewrittenLegacy["conversionWorkers"] == nil)

        for legacyMode in ["eco", "standard", "boost", "future-unknown"] {
            legacyPerformanceJSON["performanceMode"] = legacyMode
            legacyPerformanceJSON["renameWorkers"] = 1
            legacyPerformanceJSON["conversionWorkers"] = 12
            let legacy = try JSONDecoder().decode(PresetSettings.self, from: JSONSerialization.data(withJSONObject: legacyPerformanceJSON))
            assert(legacy == edited)
        }

        // Verify HardwarePerformanceProfile across Apple Silicon tiers and RAM caps
        let m1Base8GB = HardwarePerformanceProfile.forHardware(
            chipBrand: "Apple M1", totalCores: 8, performanceCores: 4, physicalMemoryGB: 8
        )
        assert(m1Base8GB.tier == .base)
        assert(m1Base8GB.exifToolAnalysisWorkers == 2)
        assert(m1Base8GB.heicConversionWorkers == 4)
        assert(m1Base8GB.avifConversionWorkers == 1)

        let m3Base16GB = HardwarePerformanceProfile.forHardware(
            chipBrand: "Apple M3", totalCores: 8, performanceCores: 4, physicalMemoryGB: 16
        )
        assert(m3Base16GB.tier == .base)
        assert(m3Base16GB.fastImageIOAnalysisWorkers == 8)
        assert(m3Base16GB.exifToolAnalysisWorkers == 4)
        assert(m3Base16GB.fileProcessingWorkers == 4)
        assert(m3Base16GB.metadataWriteWorkers == 4)
        assert(m3Base16GB.heicConversionWorkers == 6)
        assert(m3Base16GB.avifConversionWorkers == 2)

        let m4Pro24GB = HardwarePerformanceProfile.forHardware(
            chipBrand: "Apple M4 Pro", totalCores: 14, performanceCores: 10, physicalMemoryGB: 24
        )
        assert(m4Pro24GB.tier == .pro)
        assert(m4Pro24GB.fastImageIOAnalysisWorkers == 14)
        assert(m4Pro24GB.exifToolAnalysisWorkers == 6)
        assert(m4Pro24GB.fileProcessingWorkers == 8)
        assert(m4Pro24GB.metadataWriteWorkers == 8)
        assert(m4Pro24GB.heicConversionWorkers == 8)
        assert(m4Pro24GB.avifConversionWorkers == 2)

        let m4Max64GB = HardwarePerformanceProfile.forHardware(
            chipBrand: "Apple M4 Max", totalCores: 16, performanceCores: 12, physicalMemoryGB: 64
        )
        assert(m4Max64GB.tier == .max)
        assert(m4Max64GB.fastImageIOAnalysisWorkers == 16)
        assert(m4Max64GB.exifToolAnalysisWorkers == 8)
        assert(m4Max64GB.metadataWriteWorkers == 10)
        assert(m4Max64GB.heicConversionWorkers == 12)
        assert(m4Max64GB.avifConversionWorkers == 3)

        let m2Ultra128GB = HardwarePerformanceProfile.forHardware(
            chipBrand: "Apple M2 Ultra", totalCores: 24, performanceCores: 16, physicalMemoryGB: 128
        )
        assert(m2Ultra128GB.tier == .ultra)
        assert(m2Ultra128GB.fastImageIOAnalysisWorkers == 16)
        assert(m2Ultra128GB.exifToolAnalysisWorkers == 8)
        assert(m2Ultra128GB.metadataWriteWorkers == 12)
        assert(m2Ultra128GB.heicConversionWorkers == 16)
        assert(m2Ultra128GB.avifConversionWorkers == 4)

        // Conversion helper dispatches separate HEIC vs AVIF worker counts
        assert(m4Max64GB.conversionWorkers(for: .heic) == 12)
        assert(m4Max64GB.conversionWorkers(for: .avif) == 3)

        // Live host detection returns valid positive bounds
        let liveProfile = HardwarePerformanceProfile.detect()
        assert(liveProfile.fastImageIOAnalysisWorkers >= 1 && liveProfile.fastImageIOAnalysisWorkers <= liveProfile.totalCores)
        assert(liveProfile.exifToolAnalysisWorkers >= 1 && liveProfile.exifToolAnalysisWorkers <= liveProfile.totalCores)
        assert(liveProfile.heicConversionWorkers >= 1 && liveProfile.heicConversionWorkers <= liveProfile.totalCores)
        assert(liveProfile.avifConversionWorkers >= 1 && liveProfile.avifConversionWorkers <= liveProfile.totalCores)
        print("PASS: legacy performanceMode/worker keys ignored, HardwarePerformanceProfile verified across Base/Pro/Max/Ultra + live host: \(liveProfile.summaryDescription)")

        for cores in [0, 1, 2, 4, 6, 8, 10, 12, 16, 32] {
            let available = max(cores, 1)
            for requested in [Int.min, -1, 0, 1, 2, 4, 6, 10, 32, Int.max] {
                assert(WorkerConcurrency.limit(requested, activeProcessorCount: cores) == min(max(requested, 1), available))
            }
        }
        print("PASS: WorkerConcurrency safety bounds verified")

        defaults.set(Data("not JSON".utf8), forKey: "settings.presets.v1")
        let damaged = PresetStore(defaults: defaults, timeZone: zone)
        assert(damaged.storageError != nil)
        do { _ = try damaged.saveNew(name: "Test", settings: initial); fatalError("corrupt data overwritten") }
        catch PresetError.unreadableStorage {}
        assert(defaults.data(forKey: "settings.presets.v1") == Data("not JSON".utf8))
        print("PASS: unreadable storage is protected from overwrite")
    }
}
