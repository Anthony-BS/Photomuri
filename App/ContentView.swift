import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var presetStore: PresetStore

    init(presetStore: PresetStore? = nil) {
        self.presetStore = presetStore ?? PresetStore()
    }
    @AppStorage("settings.preferredPresetID") private var preferredPresetID = SettingsPreset.defaultID
    @State private var showSavePreset = false
    @State private var showManagePresets = false
    @State private var selectedFolder: URL?
    @State private var securityScopedFolderURL: URL?
    @State private var hasSecurityScopedFolderAccess = false
    @State private var isFolderDropTargeted = false
    @State private var folderDropError: String?
    @State private var showTokenGuide = false
    @State private var showEfficientVersionGuide = false
    @State private var showPreserveOriginalsGuide = false
    @State private var showSortIntoSubfoldersGuide = false
    @State private var showPerformanceGuide = false
    @AppStorage("settings.renameWorkers") private var renameWorkersText = "4"
    @AppStorage("settings.conversionWorkers") private var conversionWorkersText = "4"
    @State private var workRenameConcurrency = WorkerConcurrency.limit(4)
    @State private var workConversionConcurrency = WorkerConcurrency.limit(4)
    private enum WorkerField: Hashable { case rename, conversion }
    @FocusState private var focusedWorkerField: WorkerField?

    @AppStorage("settings.renameFiles")
    private var renameFiles = true
    @AppStorage("settings.renameTemplate")
    private var renameTemplate = "YYMMDD_hhmmss [original]"
    @AppStorage("settings.createEfficientVersion")
    private var createEfficientVersion = true
    @AppStorage("settings.convertOnlyJPEG")
    private var convertOnlyJPEG = true
    @AppStorage("settings.efficientImageFormat")
    private var efficientImageFormatRawValue = EfficientImageFormat.heic.rawValue
    @AppStorage("settings.efficientImageQuality")
    private var heicQuality = "85"
    @AppStorage("settings.reviewTimeZone")
    private var reviewTimeZone = true
    @AppStorage("settings.preserveOriginals")
    private var preserveOriginals = false
    @AppStorage("settings.sortIntoSubfolders")
    private var sortIntoSubfolders = true
    @AppStorage("settings.updateCaptureMetadata")
    private var updateCaptureMetadata = true

    @State private var stageOneResult: StageOneResult?
    @State private var stageTwoResult: StageTwoResult?
    @State private var stageThreeResult: StageThreeResult?
    @State private var activeRestoreSession: WorkRestoreSession?
    @State private var workError: String?
    @State private var safetyCheckMessage: String?
    @State private var workWasCancelled = false
    @State private var isCancellationRequested = false
    @State private var cancellationToken: WorkCancellationToken?
    @State private var analysisProgress = FileWorkProgress()
    @State private var renameProgress = FileWorkProgress()
    @State private var heicProgress = FileWorkProgress()
    @State private var isAnalyzing = false
    @State private var analysisPhase = StageOneAnalysisPhase.checkingFiles
    @State private var isRenaming = false
    @State private var isConvertingHEIC = false
    @State private var showStartConfirmation = false
    @State private var showTimeZoneReview = false
    @State private var showWorkLog = false
    @State private var workStartedAt: Date?
    @State private var workFinishedAt: Date?
    @AppStorage("settings.selectedTimeZoneIdentifier")
    private var selectedTimeZoneIdentifier = TimeZone.current.identifier
    @AppStorage("settings.applyDaylightSavingTime")
    private var applyDaylightSavingTime = true

    private let folderBookmarkKey = "settings.workFolderBookmark"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("Photomuri")
                        .font(.largeTitle)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)

                    Text("BYAstra")
                        .font(.caption)
                        .foregroundStyle(Color(white: 0.82))
                }

                Spacer()

            }
            .padding(.vertical, 16)
            .background {
                BYAstraHeaderBackground()
                    .padding(.horizontal, -24)
            }

            presetSection
            Divider()

            renameSection

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 18) {
                    HStack(spacing: 8) {
                        Toggle("Convert Image", isOn: $createEfficientVersion)
                            .font(.headline)
                            .fixedSize()
                            .disabled(isWorking)
                        Button { showEfficientVersionGuide.toggle() } label: {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("About Image Conversion")
                        .help("About Image Conversion")
                        .popover(isPresented: $showEfficientVersionGuide, arrowEdge: .leading) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Convert Image").font(.headline)
                                Text("Creates separate, storage-efficient HEIC or AVIF versions in a HEIC or AVIF subfolder inside the working folder. Conversion does not replace your source images.")
                                Text("With Convert only JPEG on, only JPG/JPEG shots are converted. Turn it off to convert all supported still image formats (such as PNG, TIFF, WebP, or HEIC→AVIF). Shots already in the target format, RAW-only shots, and videos are skipped.")
                                Text("At a Quality setting of 85% or higher, differences from the source image can be hard to notice in everyday viewing. Results vary by image and format; zooming in or further editing may reveal differences.")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(20)
                            .frame(width: 400, alignment: .leading)
                        }
                    }
                    .fixedSize()

                    HStack(spacing: 6) {
                        Text("Format")
                        Picker("Format", selection: efficientImageFormatBinding) {
                            ForEach(EfficientImageFormat.allCases) { format in
                                Text(format.displayName).tag(format)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 85)
                    }
                    .disabled(!createEfficientVersion || isWorking)

                    Divider()
                        .frame(height: 20)

                    HStack(spacing: 6) {
                        Text("Quality")
                        TextField("85", text: $heicQuality)
                            .frame(width: 55)
                            .textFieldStyle(.roundedBorder)
                        Text("%")
                    }
                    .disabled(!createEfficientVersion || isWorking)
                    Spacer(minLength: 0)
                }

                Toggle("Convert only JPEG", isOn: $convertOnlyJPEG)
                    .padding(.leading, 22)
                    .disabled(!createEfficientVersion || isWorking)
                    .help("When enabled, converts only JPG/JPEG files. Turn off to convert all supported still image formats.")
            }

            if createEfficientVersion && !qualityIsValid {
                Text("Enter a quality value from 1 to 100.")
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Review & Change Time Zone", isOn: $reviewTimeZone)

                Toggle(
                    "Update Metadata to Match Time Zone",
                    isOn: $updateCaptureMetadata
                )
                .help("Updates photo, RAW and video metadata to match the selected capture time zone.")
                .padding(.leading, 22)
                .disabled(!reviewTimeZone)

                HStack(spacing: 8) {
                    Toggle("Preserve Originals", isOn: $preserveOriginals).fixedSize()
                    Button { showPreserveOriginalsGuide.toggle() } label: {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About Preserve Originals")
                    .popover(isPresented: $showPreserveOriginalsGuide, arrowEdge: .leading) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Preserve Originals").font(.headline)
                            Text("On: original media stay unchanged in the working folder. Processed copies are created in format subfolders (when Sort into Subfolders by Format is on) or with new filenames in the working folder.")
                            Text("Off: original media are moved or renamed directly (and updated in place when time-zone metadata updates are enabled).")
                                .foregroundStyle(.secondary)
                        }
                        .padding(20).frame(width: 380, alignment: .leading)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    Toggle("Sort into Subfolders by Format", isOn: $sortIntoSubfolders).fixedSize()
                    Button { showSortIntoSubfoldersGuide.toggle() } label: {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About Sort into Subfolders by Format")
                    .popover(isPresented: $showSortIntoSubfoldersGuide, arrowEdge: .leading) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Sort into Subfolders by Format").font(.headline)
                            Text("On: organizes processed files into format subfolders (such as JPG, HEIC, PNG, RAW, VIDEO). With Preserve Originals on, copies are created inside subfolders while originals stay in place.")
                            Text("Off: renames and updates files directly inside the working folder without creating format subfolders. When Convert Image is enabled, converted HEIC/AVIF files are still saved in a HEIC or AVIF subfolder inside the working folder.")
                                .foregroundStyle(.secondary)
                        }
                        .padding(20).frame(width: 400, alignment: .leading)
                    }
                    Spacer()
                }

            }
            .disabled(isWorking)

            Divider()

            performanceSection

            Divider()

            folderAndStartSection
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 720)
        .overlay {
            if isFolderDropTargeted && canAcceptFolderDrop {
                folderDropFeedback
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isFolderDropTargeted)
        .onDrop(of: [UTType.fileURL], isTargeted: $isFolderDropTargeted) { providers in
            acceptDroppedFolder(providers)
        }
        .alert("Unable to Add Folder", isPresented: Binding(
            get: { folderDropError != nil },
            set: { if !$0 { folderDropError = nil } }
        )) {
            Button("OK", role: .cancel) { folderDropError = nil }
        } message: {
            Text(folderDropError ?? "")
        }
        .onAppear {
            finishWorkerEdit(.rename)
            finishWorkerEdit(.conversion)
            restoreSelectedFolderIfNeeded()
        }
        .onChange(of: focusedWorkerField) { previous, _ in
            if let previous { finishWorkerEdit(previous) }
        }
        .onOpenURL { url in
            NSApp.activate(ignoringOtherApps: true)
            guard canAcceptFolderDrop else {
                folderDropError = "Finish the current task or close its results before adding another folder."
                return
            }
            selectIncomingFolder(url)
        }
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        .onDisappear {
            discardRestoreSession()
            releaseSecurityScopedFolderAccess()
        }
        .alert("Original files will be modified. Continue?", isPresented: $showStartConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Start") {
                runWorkflow()
            }
        }
        .sheet(isPresented: $showTimeZoneReview, onDismiss: {
            // If dismissed via Esc without continuing into Stage 2/replan, release snapshot & token.
            if !isWorking && stageTwoResult == nil && !showWorkLog {
                finishWorkflow()
            }
        }) {
            if let analysis = stageOneResult {
                TimeZoneReviewView(
                    summaries: analysis.timeZoneSummaries,
                    referenceDate: analysis.mediaItems.map { $0.captureInstant ?? $0.captureDate }.min() ?? Date(),
                    selectedTimeZoneIdentifier: $selectedTimeZoneIdentifier,
                    applyDaylightSavingTime: $applyDaylightSavingTime,
                    onCancel: {
                        showTimeZoneReview = false
                        finishWorkflow()
                    },
                    onUseRecordedTimeZone: {
                        showTimeZoneReview = false
                        runStageTwo(with: analysis)
                    },
                    onUseSelectedTimeZone: {
                        showTimeZoneReview = false
                        replanAndRun(
                            timeZoneIdentifier: selectedTimeZoneIdentifier
                        )
                    }
                )
            }
        }
        .sheet(isPresented: $showWorkLog, onDismiss: {
            discardRestoreSession()
        }) {
            WorkLogView(
                analysis: stageOneResult,
                stageTwo: stageTwoResult,
                stageThree: stageThreeResult,
                efficientFormat: efficientImageFormat,
                efficientVersionEnabled: createEfficientVersion,
                convertOnlyJPEG: convertOnlyJPEG,
                errorMessage: workError,
                safetyCheckMessage: safetyCheckMessage,
                wasCancelled: workWasCancelled,
                workFolder: selectedFolder,
                startedAt: workStartedAt,
                finishedAt: workFinishedAt,
                renameTemplate: renameTemplate,
                renameEnabled: renameFiles,
                preserveOriginals: preserveOriginals,
                sortIntoSubfolders: sortIntoSubfolders,
                metadataEnabled: reviewTimeZone && updateCaptureMetadata,
                quality: heicQuality,
                renameTasks: workRenameConcurrency,
                conversionTasks: workConversionConcurrency,
                restoreSession: activeRestoreSession,
                onRestored: {
                    activeRestoreSession = nil
                }
            ) {
                showWorkLog = false
                discardRestoreSession()
            }
        }
        .sheet(isPresented: $showSavePreset) {
            SavePresetView(store: presetStore, currentPreset: presetSaveTarget, settings: currentSettings,
                           onSaved: { id in
                               preferredPresetID = id
                               showSavePreset = false
                           }, onCancel: { showSavePreset = false })
        }
        .sheet(isPresented: $showManagePresets) {
            ManagePresetsView(store: presetStore, selectedID: matchingPresetID) {
                showManagePresets = false
            }
        }
    }

    // Presets deliberately exclude the work folder and never replace last-used
    // settings on launch. The menu is derived from the current settings.
    private var currentSettings: PresetSettings {
        PresetSettings(renameFiles: renameFiles, renameTemplate: renameTemplate,
                       createEfficientVersion: createEfficientVersion,
                       efficientImageFormat: efficientImageFormatRawValue, quality: heicQuality,
                       reviewTimeZone: reviewTimeZone, updateCaptureMetadata: updateCaptureMetadata,
                       preserveOriginals: preserveOriginals,
                       timeZoneIdentifier: selectedTimeZoneIdentifier,
                       applyDaylightSavingTime: applyDaylightSavingTime,
                       renameWorkers: WorkerConcurrency.validatedCount(renameWorkersText),
                       conversionWorkers: WorkerConcurrency.validatedCount(conversionWorkersText),
                       convertOnlyJPEG: convertOnlyJPEG,
                       sortIntoSubfolders: sortIntoSubfolders)
    }

    private var matchingPresetID: String {
        guard workersAreValid else { return "" }
        return presetStore.matchingID(for: currentSettings, preferredID: preferredPresetID)
    }

    private var currentPreset: SettingsPreset? {
        presetStore.all.first { $0.id == matchingPresetID }
    }

    private var presetSaveTarget: SettingsPreset? {
        // Keep overwrite available after editing an applied custom preset even
        // when the settings no longer match it and the menu correctly goes blank.
        currentPreset ?? presetStore.saved.first { $0.id == preferredPresetID }
    }

    private var presetSection: some View {
        HStack(spacing: 10) {
            Text("Preset").font(.headline)
            Menu {
                ForEach(presetStore.all) { preset in
                    Button {
                        applyPreset(preset)
                    } label: {
                        if preset.id == matchingPresetID {
                            Label(preset.name, systemImage: "checkmark")
                        } else {
                            Text(preset.name)
                        }
                    }
                }
            } label: {
                Text(currentPreset?.name ?? " ")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 340, alignment: .leading)
            }
            .menuStyle(.borderedButton)
            .accessibilityLabel("Preset")
            .accessibilityValue(currentPreset?.name ?? "")
            .help(currentPreset?.name ?? "The current settings do not match a saved preset.")
            Spacer(minLength: 0)
            Button("Save…") { showSavePreset = true }
                .disabled(!workersAreValid)
            Button("Manage…") { showManagePresets = true }
        }
        .disabled(isWorking)
        .padding(.vertical, 2)
    }

    private func applyPreset(_ preset: SettingsPreset) {
        let settings = preset.settings
        preferredPresetID = preset.id
        renameFiles = settings.renameFiles
        renameTemplate = settings.renameTemplate
        createEfficientVersion = settings.createEfficientVersion
        convertOnlyJPEG = settings.convertsOnlyJPEG
        efficientImageFormatRawValue = settings.efficientImageFormat
        heicQuality = settings.quality
        reviewTimeZone = settings.reviewTimeZone
        updateCaptureMetadata = settings.updateCaptureMetadata
        preserveOriginals = settings.preserveOriginals
        sortIntoSubfolders = settings.sortsIntoSubfolders
        selectedTimeZoneIdentifier = settings.timeZoneIdentifier
        applyDaylightSavingTime = settings.usesDaylightSavingTime
        renameWorkersText = String(WorkerConcurrency.limit(settings.requestedRenameWorkers))
        conversionWorkersText = String(WorkerConcurrency.limit(settings.requestedConversionWorkers))
    }

    // MARK: - Folder Drop Feedback

    private var folderDropFeedback: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.primary.opacity(0.035))
                .padding(6)
            VStack(spacing: 12) {
                Image(systemName: "folder.badge.plus")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 56, height: 56)
                    .background(Color.accentColor.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 13))

                VStack(spacing: 6) {
                    Text("Add Folder")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("Drop here to set the working folder.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.vertical, 24)
            .padding(.horizontal, 28)
            .frame(width: 340)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.12), radius: 16, x: 0, y: 6)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Bottom Work Area

    private var activeCPUCount: Int { max(ProcessInfo.processInfo.activeProcessorCount, 1) }

    private var workersAreValid: Bool {
        WorkerConcurrency.validatedCount(renameWorkersText) != nil &&
        WorkerConcurrency.validatedCount(conversionWorkersText) != nil
    }

    private func workerBinding(_ field: WorkerField) -> Binding<String> {
        Binding(get: {
            field == .rename ? renameWorkersText : conversionWorkersText
        }, set: { value in
            let normalized = WorkerConcurrency.normalizedInput(value)
            if field == .rename { renameWorkersText = normalized }
            else { conversionWorkersText = normalized }
        })
    }

    private func finishWorkerEdit(_ field: WorkerField) {
        let text = field == .rename ? renameWorkersText : conversionWorkersText
        let normalized = WorkerConcurrency.normalizedInput(text)
        let value = WorkerConcurrency.validatedCount(normalized) ?? WorkerConcurrency.limit(4)
        if field == .rename { renameWorkersText = String(value) }
        else { conversionWorkersText = String(value) }
    }

    private func workerStepperBinding(_ field: WorkerField) -> Binding<Int> {
        Binding(get: {
            let text = field == .rename ? renameWorkersText : conversionWorkersText
            let normalized = WorkerConcurrency.normalizedInput(text)
            return WorkerConcurrency.validatedCount(normalized) ?? WorkerConcurrency.limit(4)
        }, set: { value in
            workerBinding(field).wrappedValue = String(WorkerConcurrency.limit(value))
        })
    }

    private var performanceSection: some View {
        HStack(spacing: 10) {
            Text("Performance").font(.headline).fixedSize()
            Button { showPerformanceGuide.toggle() } label: {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("About Worker Counts")
            .help("About Worker Counts")
            .popover(isPresented: $showPerformanceGuide, arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Worker Counts").font(.headline)
                    Text("Rename/Metadata controls concurrent renaming, sorting, copying, metadata updates, and fast ImageIO analysis (when time-zone review is off). Convert controls concurrent HEIC/AVIF conversions.")
                    Text("Default: 4 workers for each stage. Enter a whole number from 1 to \(activeCPUCount), the active CPU count on this Mac. Out-of-range numbers are adjusted automatically.")
                    Text("These are concurrent file tasks, not dedicated CPU cores. macOS schedules the work, and an encoder may use additional threads.")
                    Text("Higher counts use more memory and may slow other apps. More workers are not always faster; compare the stages separately. Settings are saved and included in presets.")
                        .foregroundStyle(.secondary)
                }
                .padding(20).frame(width: 390, alignment: .leading)
            }
            HStack(spacing: 6) {
                Text("Rename/Metadata").fixedSize()
                TextField("4", text: workerBinding(.rename))
                    .textFieldStyle(.roundedBorder).frame(width: 44)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedWorkerField, equals: .rename)
                    .onSubmit { finishWorkerEdit(.rename) }
                    .accessibilityLabel("Rename/Metadata workers")
                    .help("Concurrent file processing tasks: 1–\(activeCPUCount). Default: 4.")
                Stepper("Rename/Metadata workers", value: workerStepperBinding(.rename), in: 1...activeCPUCount)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("Adjust Rename/Metadata workers: 1–\(activeCPUCount).")
            }
            .disabled(isWorking)
            HStack(spacing: 6) {
                Text("Convert").fixedSize()
                TextField("4", text: workerBinding(.conversion))
                    .textFieldStyle(.roundedBorder).frame(width: 44)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedWorkerField, equals: .conversion)
                    .onSubmit { finishWorkerEdit(.conversion) }
                    .accessibilityLabel("Convert workers")
                    .help("Concurrent HEIC/AVIF tasks: 1–\(activeCPUCount). Default: 4.")
                Stepper("Convert workers", value: workerStepperBinding(.conversion), in: 1...activeCPUCount)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("Adjust Convert workers: 1–\(activeCPUCount).")
            }
            .disabled(isWorking)
            Text("1–\(activeCPUCount)")
                .font(.caption).foregroundStyle(workersAreValid ? Color.secondary : .red)
                .help(workersAreValid ? "Allowed workers per stage." : "Enter a whole number from 1 to \(activeCPUCount).")
            Spacer(minLength: 0)
        }
    }

    private var folderAndStartSection: some View {
        HStack(spacing: 10) {
            Text("Location")
                .font(.headline)
                .fixedSize()
            Text(isWorking ? workProgressTitle : selectedFolder?.path ?? "No folder selected.")
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 10)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .frame(height: 30)
                .background {
                    ZStack(alignment: .leading) {
                        Color.secondary.opacity(0.08)
                        GeometryReader { geometry in
                            Rectangle()
                                .fill(Color.blue.opacity(0.22))
                                .frame(width: geometry.size.width * min(max(workProgressValue, 0), 1))
                                .opacity(isWorking ? 1 : 0)
                        }
                    }
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .help(isWorking ? workProgressTitle : selectedFolder?.path ?? "No folder selected.")
                .accessibilityLabel(isWorking ? "Task progress" : "Location path")
                .accessibilityValue(isWorking ? workProgressTitle : selectedFolder?.path ?? "Idle")

            Button("Choose...") {
                selectFolder()
            }
            .fixedSize()
            .disabled(isWorking)

            Button(headerActionTitle) {
                if isWorking {
                    requestCancellation()
                } else if preserveOriginals {
                    runWorkflow()
                } else {
                    showStartConfirmation = true
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(isWorking ? .red : .accentColor)
            .fixedSize()
            .disabled(headerActionIsDisabled)
        }
    }

    private var workProgressTitle: String {
        if isAnalyzing {
            switch analysisPhase {
            case .checkingFiles: return "1/3 Checking Files…"
            case .readingMetadata: return "1/3 Analyzing Files \(analysisProgress.countText)"
            case .planning: return "1/3 Updating File Plan \(analysisProgress.countText)"
            }
        }
        if isRenaming {
            return "2/3 Renaming & Sorting Files \(renameProgress.countText)"
        }
        return "3/3 Converting to \(efficientImageFormat.displayName) \(heicProgress.countText)"
    }

    private var workProgressValue: Double {
        if isAnalyzing { return analysisProgress.fraction }
        if isRenaming { return renameProgress.fraction }
        if isConvertingHEIC { return heicProgress.fraction }
        return 0
    }

    private var efficientImageFormat: EfficientImageFormat {
        EfficientImageFormat(rawValue: efficientImageFormatRawValue) ?? .heic
    }

    private var efficientImageFormatBinding: Binding<EfficientImageFormat> {
        Binding(
            get: { efficientImageFormat },
            set: { efficientImageFormatRawValue = $0.rawValue }
        )
    }

    private var headerActionTitle: String {
        if !isWorking { return "Start" }
        return isCancellationRequested ? "Cancelling…" : "Cancel Task"
    }

    private var headerActionIsDisabled: Bool {
        if isWorking { return isCancellationRequested }
        return selectedFolder == nil ||
        (renameFiles && !templateValidation.isValid) ||
        !qualityIsValid || !workersAreValid
    }

    private var isWorking: Bool {
        isAnalyzing || isRenaming || isConvertingHEIC
    }

    private var renameSection: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                HStack(spacing: 8) {
                    Toggle("Rename Files", isOn: $renameFiles)
                        .font(.headline)
                        .fixedSize()
                        .disabled(isWorking)
                    Button { showTokenGuide.toggle() } label: {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Filename Tokens")
                    .help("Filename Tokens")
                    .popover(isPresented: $showTokenGuide, arrowEdge: .leading) {
                        tokenGuide.padding(20).frame(width: 620)
                    }
                }
                .fixedSize()
                TextField("Filename Template", text: $renameTemplate)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .disabled(!renameFiles || isWorking)
            }

            GridRow {
                Text("Preview")
                    .font(.body)
                    .padding(.leading, 22)
                Text(previewFilename)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .gridCellUnsizedAxes(.horizontal)
            }
            .foregroundStyle(renameFiles && !isWorking ? Color.primary : Color.secondary)
            .disabled(!renameFiles || isWorking)
            if let error = templateValidation.errorMessage {
                GridRow {
                    Text(error).foregroundStyle(.red).font(.caption)
                        .gridCellColumns(2)
                        .opacity(renameFiles ? 1 : 0)
                        .accessibilityHidden(!renameFiles)
                }
            }
            if let warning = templateValidation.warningMessage {
                GridRow {
                    Text(warning).foregroundStyle(.orange).font(.caption)
                        .gridCellColumns(2)
                        .opacity(renameFiles ? 1 : 0)
                        .accessibilityHidden(!renameFiles)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tokenGuide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Filename Tokens")
                .font(.headline)

            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 4) {
                    tokenRow("YY", "2-digit year (2026 → 26)")
                    tokenRow("YYYY", "4-digit year (2026 → 2026)")
                    tokenRow("MM", "2-digit month (March → 03)")
                    tokenRow("DD", "2-digit day (3 → 03)")
                    tokenRow("hh", "24-hour time (11 PM → 23)")
                    tokenRow("mm", "2-digit minute")
                    tokenRow("ss", "2-digit second")
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                VStack(alignment: .leading, spacing: 4) {
                    tokenRow("[original]", "Original filename (no extension)")
                    tokenRow("[s1]", "Sequence 1–9, repeating")
                    tokenRow("[s2]", "Sequence 01–99, repeating")
                    tokenRow("[s3]", "Sequence 001–999, repeating")
                    tokenRow("[s4]", "Sequence 0001–9999, repeating")
                    tokenRow("[s5]", "Sequence 00001–99999, repeating")
                    tokenRow("\"\"", "Literal text (e.g. \"abc\" → abc)")
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }

            Text("Spaces and underscores are kept exactly where you enter them. Filenames cannot contain '/', ':', line breaks, or start with '.'.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Text inside double quotes is treated as literal text, not tokens. The quotes themselves are omitted from the filename.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Applies to all supported still images (JPG, HEIC/HEIF/HIF, AVIF, PNG, TIFF, WebP, GIF, JXL, BMP), RAW files, and videos.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Token Description

    private func tokenRow(
        _ token: String,
        _ description: String
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(token)
                .font(.system(.caption, design: .monospaced))
                .frame(width: 72, alignment: .leading)

            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()
        }
    }

    // MARK: - Preview

    private var previewFilename: String {
        let components = DateComponents(
            calendar: Calendar.current,
            year: 2026,
            month: 9,
            day: 10,
            hour: 10,
            minute: 12,
            second: 56
        )

        guard let date = components.date else {
            return ""
        }

        return RenameTemplateParser.render(
            template: renameTemplate,
            date: date,
            originalStem: "DSC_1234",
            sequenceIndex: 1,
            fileExtension: "JPG"
        )
    }

    // MARK: - Validation

    private var templateValidation: RenameTemplateValidationResult {
        RenameTemplateValidator.validate(renameTemplate)
    }

    private var qualityIsValid: Bool {
        if !createEfficientVersion {
            return true
        }

        guard let value = Int(heicQuality) else {
            return false
        }

        return (1...100).contains(value)
    }

    // MARK: - Workflow

    private func runWorkflow() {
        guard let selectedFolder,
              let renameCount = WorkerConcurrency.validatedCount(renameWorkersText),
              let convertCount = WorkerConcurrency.validatedCount(conversionWorkersText) else {
            return
        }

        workStartedAt = Date()
        let activeCPUs = ProcessInfo.processInfo.activeProcessorCount
        workRenameConcurrency = WorkerConcurrency.limit(renameCount, activeProcessorCount: activeCPUs)
        workConversionConcurrency = WorkerConcurrency.limit(convertCount, activeProcessorCount: activeCPUs)
        discardRestoreSession()
        workFinishedAt = nil
        stageOneResult = nil
        stageTwoResult = nil
        stageThreeResult = nil
        workError = nil
        safetyCheckMessage = nil
        workWasCancelled = false
        isCancellationRequested = false
        showWorkLog = false
        analysisProgress = FileWorkProgress()
        analysisPhase = .checkingFiles
        renameProgress = FileWorkProgress()
        heicProgress = FileWorkProgress()
        isAnalyzing = true

        let token = WorkCancellationToken()
        cancellationToken = token

        let template = renameTemplate
        let renameEnabled = renameFiles
        let keepOriginals = preserveOriginals
        let sortSubfolders = sortIntoSubfolders
        let shouldReviewTimeZone = reviewTimeZone
        let shouldUpdateMetadata = reviewTimeZone && updateCaptureMetadata
        let analysisWorkers = workRenameConcurrency
        let progressThrottle = UIProgressThrottle()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try token.check()
                let analysis = try StageOneAnalyzer().analyze(
                    folderURL: selectedFolder,
                    renameTemplate: template,
                    renameEnabled: renameEnabled,
                    preserveOriginals: keepOriginals,
                    sortIntoSubfolders: sortSubfolders,
                    updateCaptureMetadata: shouldUpdateMetadata,
                    captureSnapshot: shouldReviewTimeZone,
                    preferFastImageIO: !shouldReviewTimeZone,
                    workerCount: analysisWorkers,
                    cancellationToken: token,
                    observer: StageOneAnalysisObserver { phase in
                        DispatchQueue.main.async { analysisPhase = phase }
                    }
                ) { completed, total in
                    progressThrottle.deliver(completed: completed, total: total) { c, t in
                        DispatchQueue.main.async {
                            analysisProgress = FileWorkProgress(completed: c, total: t)
                        }
                    }
                }

                DispatchQueue.main.async {
                    stageOneResult = analysis
                    isAnalyzing = false

                    guard analysis.canContinue else {
                        finishWorkflow()
                        showWorkLog = true
                        return
                    }

                    if shouldReviewTimeZone {
                        let refDate = analysis.mediaItems.map { $0.captureInstant ?? $0.captureDate }.min() ?? Date()
                        selectedTimeZoneIdentifier = suggestedTimeZoneIdentifier(
                            from: analysis.timeZoneSummaries,
                            on: refDate
                        )
                        showTimeZoneReview = true
                    } else {
                        runStageTwo(with: analysis)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    finishWithError(error)
                }
            }
        }
    }

    private func replanAndRun(
        timeZoneIdentifier: String?
    ) {
        let timeZone = timeZoneIdentifier.flatMap(TimeZone.init(identifier:))
        guard let selectedFolder, timeZoneIdentifier == nil || timeZone != nil else {
            workError = "The selected time zone is unavailable."
            finishWorkflow()
            showWorkLog = true
            return
        }

        workError = nil
        analysisProgress = FileWorkProgress()
        analysisPhase = .checkingFiles
        renameProgress = FileWorkProgress()
        heicProgress = FileWorkProgress()
        isAnalyzing = true

        let token = cancellationToken ?? WorkCancellationToken()
        cancellationToken = token

        let template = renameTemplate
        let renameEnabled = renameFiles
        let keepOriginals = preserveOriginals
        let sortSubfolders = sortIntoSubfolders
        let shouldUpdateMetadata = reviewTimeZone && updateCaptureMetadata
        let useDST = applyDaylightSavingTime
        let snapshot = stageOneResult?.metadataSnapshot
        let progressThrottle = UIProgressThrottle()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let analysis = try StageOneAnalyzer(applyDaylightSavingTime: useDST).analyze(
                    folderURL: selectedFolder,
                    renameTemplate: template,
                    timeZoneOverride: timeZone,
                    renameEnabled: renameEnabled,
                    preserveOriginals: keepOriginals,
                    sortIntoSubfolders: sortSubfolders,
                    updateCaptureMetadata: shouldUpdateMetadata,
                    captureSnapshot: false,
                    metadataSnapshot: snapshot,
                    cancellationToken: token,
                    observer: StageOneAnalysisObserver { phase in
                        DispatchQueue.main.async { analysisPhase = phase }
                    }
                ) { completed, total in
                    progressThrottle.deliver(completed: completed, total: total) { c, t in
                        DispatchQueue.main.async {
                            analysisProgress = FileWorkProgress(completed: c, total: t)
                        }
                    }
                }

                DispatchQueue.main.async {
                    stageOneResult = analysis
                    isAnalyzing = false

                    guard analysis.canContinue else {
                        finishWorkflow()
                        showWorkLog = true
                        return
                    }
                    runStageTwo(with: analysis)
                }
            } catch {
                DispatchQueue.main.async {
                    finishWithError(error)
                }
            }
        }
    }

    private func suggestedTimeZoneIdentifier(
        from summaries: [CaptureTimeZoneSummary],
        on referenceDate: Date
    ) -> String {
        let knownOffsets = Set(summaries.compactMap(\.offsetSeconds))
        guard knownOffsets.count == 1,
              let offset = knownOffsets.first else {
            return TimeZone.current.identifier
        }
        return TimeZoneCatalog.suggestedIdentifier(forOffset: offset, on: referenceDate)
            ?? TimeZone.current.identifier
    }

    private func runStageTwo(with analysis: StageOneResult) {
        renameProgress = FileWorkProgress(total: analysis.renamePlan.count)
        isRenaming = true
        let keepOriginals = preserveOriginals
        let shouldUpdateMetadata = reviewTimeZone && updateCaptureMetadata
        let shouldCreateEfficientVersion = createEfficientVersion
        let format = efficientImageFormat
        let onlyJPEG = convertOnlyJPEG
        let token = cancellationToken ?? WorkCancellationToken()
        cancellationToken = token
        let workFolder = selectedFolder
        let workers = workRenameConcurrency

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard let workFolder else {
                    throw WorkSafetyPreflightError.cannotWrite(
                        "The working folder could not be found."
                    )
                }
                let safetyResult = try WorkSafetyPreflight().validate(
                    workFolderURL: workFolder,
                    stageOneResult: analysis,
                    preserveOriginals: keepOriginals,
                    updateCaptureMetadata: shouldUpdateMetadata,
                    createEfficientVersion: shouldCreateEfficientVersion,
                    efficientFormat: format,
                    convertOnlyJPEG: onlyJPEG,
                    cancellationToken: token
                )
                DispatchQueue.main.async {
                    safetyCheckMessage = safetyCheckSummary(safetyResult)
                }

                let progressThrottle = UIProgressThrottle()
                let renameResult = try StageTwoExecutor(workerCount: workers).execute(
                    stageOneResult: analysis,
                    preserveOriginals: keepOriginals,
                    updateCaptureMetadata: shouldUpdateMetadata,
                    retainRestoreBackup: true,
                    cancellationToken: token
                ) { completed, total in
                    progressThrottle.deliver(completed: completed, total: total) { c, t in
                        DispatchQueue.main.async {
                            renameProgress = FileWorkProgress(completed: c, total: t)
                        }
                    }
                }

                DispatchQueue.main.async {
                    stageTwoResult = renameResult
                    if let undoRecord = renameResult.undoRecord, undoRecord.hasChanges {
                        let session = WorkRestoreSession(stageTwo: undoRecord)
                        session.registerBackup()
                        activeRestoreSession = session
                    }
                    isRenaming = false

                    if token.isCancelled {
                        finishWithError(
                            WorkCancellationError.afterFileProcessing
                        )
                        return
                    }

                    if shouldCreateEfficientVersion {
                        runStageThree(with: analysis)
                    } else {
                        finishWorkflow()
                        showWorkLog = true
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    finishWithError(error)
                }
            }
        }
    }

    private func runStageThree(with analysis: StageOneResult) {
        guard let quality = Int(heicQuality) else {
            finishWorkflow()
            showWorkLog = true
            return
        }

        let format = efficientImageFormat
        let onlyJPEG = convertOnlyJPEG
        heicProgress = FileWorkProgress(total: analysis.shots.filter { shot in
            shot.conversionCandidate(for: format, convertOnlyJPEG: onlyJPEG) != nil
        }.count)
        isConvertingHEIC = true
        let workers = workConversionConcurrency
        let token = cancellationToken ?? WorkCancellationToken()
        cancellationToken = token
        let progressThrottle = UIProgressThrottle()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let conversionResult = try HEICConverter(workerCount: workers).convert(
                    stageOneResult: analysis,
                    format: format,
                    quality: quality,
                    convertOnlyJPEG: onlyJPEG,
                    cancellationToken: token
                ) { completed, total in
                    progressThrottle.deliver(completed: completed, total: total) { c, t in
                        DispatchQueue.main.async {
                            heicProgress = FileWorkProgress(completed: c, total: t)
                        }
                    }
                }

                DispatchQueue.main.async {
                    stageThreeResult = conversionResult
                    if let stageThreeUndo = conversionResult.undoRecord, stageThreeUndo.hasChanges {
                        var session = activeRestoreSession ?? WorkRestoreSession()
                        session.stageThree = stageThreeUndo
                        activeRestoreSession = session
                    }
                    isConvertingHEIC = false
                    finishWorkflow()
                    showWorkLog = true
                }
            } catch {
                DispatchQueue.main.async {
                    finishWithError(error)
                }
            }
        }
    }

    private func requestCancellation() {
        guard isWorking, !isCancellationRequested else { return }
        isCancellationRequested = true
        cancellationToken?.cancel()
    }

    private func discardRestoreSession() {
        activeRestoreSession?.discard()
        activeRestoreSession = nil
    }

    private func finishWorkflow() {
        workFinishedAt = Date()
        isAnalyzing = false
        isRenaming = false
        isConvertingHEIC = false
        isCancellationRequested = false
        cancellationToken = nil
        stageOneResult?.metadataSnapshot = nil
    }

    private func finishWithError(_ error: Error) {
        workWasCancelled = isCancellationError(error)
        workError = error.localizedDescription
        finishWorkflow()
        showWorkLog = true
    }

    private func isCancellationError(_ error: Error) -> Bool {
        if error is WorkCancellationError { return true }
        if let stageTwoError = error as? StageTwoExecutorError,
           case .cancelled = stageTwoError {
            return true
        }
        if let conversionError = error as? HEICConverterError,
           case .cancelled = conversionError {
            return true
        }
        return false
    }

    private func safetyCheckSummary(
        _ result: WorkSafetyPreflightResult
    ) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return "Write access verified · Required space: approximately " +
        formatter.string(fromByteCount: result.requiredBytes) +
        " · Available: " +
        formatter.string(fromByteCount: result.availableBytes)
    }

    // MARK: - Folder Picker

    private var canAcceptFolderDrop: Bool {
        !isWorking && !showStartConfirmation && !showTimeZoneReview && !showWorkLog
        && !showSavePreset && !showManagePresets
    }

    private func acceptDroppedFolder(_ providers: [NSItemProvider]) -> Bool {
        guard canAcceptFolderDrop else { return false }
        guard providers.count == 1, let provider = providers.first else {
            folderDropError = "Drag one working folder at a time."
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
            let url: URL?
            if let value = item as? URL {
                url = value
            } else if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let text = item as? String {
                url = URL(string: text)
            } else {
                url = nil
            }
            DispatchQueue.main.async {
                isFolderDropTargeted = false
                guard canAcceptFolderDrop else { return }
                guard error == nil, let url, url.isFileURL else {
                    folderDropError = "Unable to read the folder path. Select it again using Choose…"
                    return
                }
                selectIncomingFolder(url)
            }
        }
        return true
    }

    private func selectIncomingFolder(_ url: URL) {
        guard url.isFileURL else {
            folderDropError = "Choose a local working folder."
            return
        }
        let scopedAccess = url.startAccessingSecurityScopedResource()
        defer { if scopedAccess { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true, values.isPackage != true else {
            folderDropError = "Choose a folder containing photos or videos. Files and apps cannot be added as the working folder."
            return
        }
        setWorkFolder(url)
    }

    private func setWorkFolder(_ folderURL: URL) {
        discardRestoreSession()
        rememberSelectedFolder(folderURL)
        stageOneResult = nil
        stageTwoResult = nil
        stageThreeResult = nil
        workError = nil
        safetyCheckMessage = nil
        workWasCancelled = false
        workStartedAt = nil
        workFinishedAt = nil
        isCancellationRequested = false
        cancellationToken = nil
        showTimeZoneReview = false
        showWorkLog = false
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Folder to Organize"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let folderURL = panel.url {
            setWorkFolder(folderURL)
        }
    }

    private func rememberSelectedFolder(_ folderURL: URL) {
        releaseSecurityScopedFolderAccess()

        selectedFolder = folderURL
        securityScopedFolderURL = folderURL
        hasSecurityScopedFolderAccess =
        folderURL.startAccessingSecurityScopedResource()

        do {
            let bookmark = try folderURL.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmark, forKey: folderBookmarkKey)
        } catch {
            UserDefaults.standard.removeObject(forKey: folderBookmarkKey)
        }
    }

    private func restoreSelectedFolderIfNeeded() {
        if let selectedFolder {
            if !hasSecurityScopedFolderAccess || securityScopedFolderURL != selectedFolder {
                releaseSecurityScopedFolderAccess()
                securityScopedFolderURL = selectedFolder
                hasSecurityScopedFolderAccess =
                selectedFolder.startAccessingSecurityScopedResource()
            }
            return
        }

        guard let bookmark = UserDefaults.standard.data(
            forKey: folderBookmarkKey
        ) else {
            return
        }

        do {
            var isStale = false
            let folderURL = try URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            // Acquire security-scoped access BEFORE probing fileExists in App Sandbox.
            let accessed = folderURL.startAccessingSecurityScopedResource()
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(
                atPath: folderURL.path,
                isDirectory: &isDirectory
            ), isDirectory.boolValue else {
                if accessed { folderURL.stopAccessingSecurityScopedResource() }
                UserDefaults.standard.removeObject(forKey: folderBookmarkKey)
                return
            }

            selectedFolder = folderURL
            securityScopedFolderURL = folderURL
            hasSecurityScopedFolderAccess = accessed

            if isStale {
                let refreshedBookmark = try folderURL.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                UserDefaults.standard.set(
                    refreshedBookmark,
                    forKey: folderBookmarkKey
                )
            }
        } catch {
            UserDefaults.standard.removeObject(forKey: folderBookmarkKey)
            selectedFolder = nil
            securityScopedFolderURL = nil
            hasSecurityScopedFolderAccess = false
        }
    }

    private func releaseSecurityScopedFolderAccess() {
        if hasSecurityScopedFolderAccess {
            securityScopedFolderURL?.stopAccessingSecurityScopedResource()
        }
        hasSecurityScopedFolderAccess = false
        securityScopedFolderURL = nil
    }
}

#Preview {
    ContentView()
}
