import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct WorkLogView: View {
    let analysis: StageOneResult?
    let stageTwo: StageTwoResult?
    let stageThree: StageThreeResult?
    let efficientFormat: EfficientImageFormat
    let efficientVersionEnabled: Bool
    let convertOnlyJPEG: Bool
    let errorMessage: String?
    let safetyCheckMessage: String?
    let wasCancelled: Bool
    let workFolder: URL?
    let startedAt: Date?
    let finishedAt: Date?
    let renameTemplate: String
    let renameEnabled: Bool
    let preserveOriginals: Bool
    let sortIntoSubfolders: Bool
    let metadataEnabled: Bool
    let quality: String
    let renameTasks: Int
    let conversionTasks: Int
    let onClose: () -> Void
    @State private var logActionMessage: String?

    private var completedSuccessfully: Bool {
        errorMessage == nil &&
        analysis?.collisions.isEmpty == true &&
        stageTwo != nil &&
        (!efficientVersionEnabled || stageThree != nil)
    }

    private var completedWithWarnings: Bool {
        completedSuccessfully && !(analysis?.metadataWarnings.isEmpty ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: statusIconName)
                    .foregroundStyle(statusColor)
                    .font(.title2)

                Text(statusTitle)
                    .font(.title2)
                    .fontWeight(.semibold)
            }

            VStack(alignment: .leading, spacing: 10) {
                if let analysis {
                    logRow(
                        title: "1/3 File Analysis",
                        detail: analysisDetail(analysis)
                    )

                    if analysis.ignoredFileCount > 0 {
                        let exts = analysis.ignoredExtensions.isEmpty
                            ? ""
                            : " (\(analysis.ignoredExtensions.joined(separator: ", ")))"
                        logRow(
                            title: "Unsupported Files",
                            detail: "\(analysis.ignoredFileCount) unsupported files ignored\(exts)"
                        )
                    }

                    if !analysis.collisions.isEmpty {
                        logRow(
                            title: "Filename Conflicts",
                            detail: "\(analysis.collisions.count) conflicts found. File processing did not begin."
                        )
                    }

                    if !analysis.metadataWarnings.isEmpty {
                        metadataWarnings(analysis.metadataWarnings)
                    }
                }

                if let stageTwo {
                    logRow(
                        title: "2/3 File Processing",
                        detail: stageTwoDetail(stageTwo)
                    )
                }

                if let stageThree {
                    logRow(
                        title: "3/3 \(efficientFormat.displayName) Conversion",
                        detail: "Converted: \(stageThree.convertedCount), Skipped: \(stageThree.skippedCount)"
                    )
                } else if stageTwo != nil && !efficientVersionEnabled {
                    logRow(title: "3/3 HEIC/AVIF Copies", detail: "Creation disabled")
                }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(wasCancelled ? .orange : .red)
                        .textSelection(.enabled)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            if analysis?.exifToolVersion != nil || safetyCheckMessage != nil {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Environment & Safety Checks")
                        .font(.headline)

                    if let version = analysis?.exifToolVersion {
                        logRow(title: "ExifTool", detail: "Version \(version)")
                    }

                    if let safetyCheckMessage {
                        logRow(title: "Preflight Safety Check", detail: safetyCheckMessage)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            HStack {
                Button("Open Output Folder") {
                    guard let workFolder else { return }
                    if !NSWorkspace.shared.open(workFolder) {
                        logActionMessage = "Unable to open the output folder. Check that the folder still exists."
                    }
                }
                .disabled(workFolder == nil)

                Button("Save Detailed Log…", action: saveDetailedLog)

                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
            if let logActionMessage {
                Text(logActionMessage)
                    .font(.caption)
                    .textSelection(.enabled)
            }
        }
        .padding(24)
        .frame(width: 680)
    }

    private var statusTitle: String {
        if completedWithWarnings { return "Task Completed with Warnings" }
        if completedSuccessfully { return "Task Completed" }
        if wasCancelled { return "Task Cancelled" }
        return "Task Not Completed"
    }

    private func saveDetailedLog() {
        let panel = NSSavePanel()
        panel.title = "Save Detailed Log"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        panel.nameFieldStringValue = "Photomuri_\(formatter.string(from: startedAt ?? Date())).txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try detailedLog.write(to: url, atomically: true, encoding: .utf8)
            logActionMessage = "Log saved: \(url.lastPathComponent)"
        } catch {
            logActionMessage = "Unable to save the log: \(error.localizedDescription)"
        }
    }

    private var detailedLog: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        let wallClock = DateFormatter()
        wallClock.locale = Locale(identifier: "en_US_POSIX")
        wallClock.timeZone = Calendar.current.timeZone
        wallClock.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines = [
            "Photomuri Detailed Task Log",
            "Status: \(statusTitle)",
            "Started: \(startedAt.map { formatter.string(from: $0) } ?? "Not recorded")",
            "Finished: \(finishedAt.map { formatter.string(from: $0) } ?? "Not recorded")",
            "Location: \(workFolder?.path ?? "None")",
            "Performance: Concurrent Rename/Metadata workers: \(renameTasks) / Concurrent Convert workers: \(conversionTasks)",
            "Rename files: \(renameEnabled ? "On" : "Off") / Template: \(renameTemplate)",
            "Preserve originals: \(preserveOriginals ? "On" : "Off")",
            "Sort into subfolders by format: \(sortIntoSubfolders ? "On" : "Off")",
            "Update metadata: \(metadataEnabled ? "On" : "Off")",
            "Time zone: \(analysis?.timeZoneOverrideIdentifier ?? "Use recorded time zone")",
            "Apply DST: \(analysis?.applyDaylightSavingTime == false ? "Off" : "On")",
            "Convert image: \(efficientVersionEnabled ? efficientFormat.displayName : "Off") / Convert only JPEG: \(convertOnlyJPEG ? "On" : "Off") / Quality: \(quality)%",
            "ExifTool: \(analysis?.exifToolVersion ?? "Not invoked (fast ImageIO) or not verified")",
            "Safety check: \(safetyCheckMessage ?? "Completion not recorded")", "",
            "[Task Results]"
        ]
        if let analysis {
            lines.append(analysisDetail(analysis))
            if analysis.ignoredFileCount > 0 {
                let exts = analysis.ignoredExtensions.isEmpty ? "" : " (\(analysis.ignoredExtensions.joined(separator: ", ")))"
                lines.append("Unsupported files ignored: \(analysis.ignoredFileCount)\(exts)")
            }
        }
        if let stageTwo {
            lines.append(stageTwoDetail(stageTwo))
            lines.append("Processed: \(stageTwo.classifiedCount) / Copied: \(stageTwo.copiedCount) / Metadata updated: \(stageTwo.metadataUpdatedCount)")
        } else {
            lines.append("File processing: Completion not recorded (paths below show the planned destinations)")
        }
        if let stageThree {
            lines.append("\(efficientFormat.displayName): Converted: \(stageThree.convertedCount) / Skipped: \(stageThree.skippedCount)")
            lines.append("Peak concurrent conversion tasks: \(stageThree.peakConcurrentTasks)")
        } else {
            lines.append("HEIC/AVIF conversion: \(efficientVersionEnabled ? "Completion not recorded" : "Disabled")")
        }
        if let errorMessage { lines.append("Error/Cancellation: \(errorMessage)") }
        if let analysis {
            lines.append("\n[File Analysis & Destinations]")
            lines.append("Capture times are the local times used in filenames. Metadata fields show the values read during analysis.")
            for plan in analysis.renamePlan {
                lines.append("\nSource: \(plan.mediaItem.sourceURL.path)")
                lines.append("Destination: \(plan.destinationURL.path)")
                lines.append("Format: \(plan.mediaItem.kind.rawValue) / Shot: \(plan.shotID) / Sequence: \(plan.sequenceIndex)")
                lines.append("Capture time: \(plan.mediaItem.captureWallClock?.formattedDisplay ?? wallClock.string(from: plan.mediaItem.captureDate))")
                lines.append(plan.mediaItem.captureDateDetails)
                lines.append("File processing: \(stageTwo != nil ? "Completed" : "Completion not verified") / Rename plan: \(plan.shouldRename ? "Rename" : "Skip (keep filename)")")
            }
            lines.append("\n[HEIC/AVIF Conversion Plan & Results]")
            let planByMediaID = Dictionary(
                uniqueKeysWithValues: analysis.renamePlan.map { ($0.mediaItem.id, $0) }
            )
            for shot in analysis.shots {
                guard efficientVersionEnabled else { break }
                if let candidate = shot.conversionCandidate(for: efficientFormat, convertOnlyJPEG: convertOnlyJPEG),
                   let plan = planByMediaID[candidate.id] {
                    let baseFolder = analysis.workFolderURL
                        ?? plan.destinationURL.deletingLastPathComponent().deletingLastPathComponent()
                    let output = baseFolder
                        .appendingPathComponent(efficientFormat.folderName)
                        .appendingPathComponent(plan.destinationURL.lastPathComponent)
                        .deletingPathExtension().appendingPathExtension(efficientFormat.fileExtension)
                    lines.append("\(candidate.sourceURL.lastPathComponent) → \(output.path): \(stageThree != nil ? "Converted" : "Completion not verified")")
                } else {
                    let reason: String
                    if shot.items.contains(where: { $0.kind == efficientFormat.targetMediaKind }) {
                        reason = "already in \(efficientFormat.displayName) format"
                    } else if convertOnlyJPEG && shot.items.contains(where: { $0.kind.isStillImage }) {
                        reason = "no JPEG (Convert only JPEG is on)"
                    } else {
                        reason = "RAW only or video"
                    }
                    lines.append("\(shot.originalStem): Skipped (\(reason))")
                }
            }
            lines.append("\n[Conflicts & Warnings]")
            for collision in analysis.collisions {
                lines.append("Conflict: \(collision.destinationURL.path) / \(collision.reason)")
                lines.append(contentsOf: collision.sourceURLs.map { "  Source: \($0.path)" })
            }
            lines.append(contentsOf: analysis.metadataWarnings.map(warningDetail))
            if analysis.collisions.isEmpty && analysis.metadataWarnings.isEmpty { lines.append("None") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private var statusIconName: String {
        if completedWithWarnings { return "exclamationmark.triangle.fill" }
        if completedSuccessfully { return "checkmark.circle.fill" }
        if wasCancelled { return "stop.circle.fill" }
        return "exclamationmark.triangle.fill"
    }

    private var statusColor: Color {
        if completedWithWarnings { return .orange }
        if completedSuccessfully { return .green }
        return .orange
    }

    private func logRow(title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .fontWeight(.medium)
                .frame(width: 170, alignment: .leading)
            Text(detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metadataWarnings(
        _ warnings: [MetadataReadWarning]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Metadata Warnings: \(warnings.count)")
                .fontWeight(.medium)
                .foregroundStyle(.orange)

            ForEach(Array(warnings.prefix(6))) { warning in
                Text(warningDetail(warning))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if warnings.count > 6 {
                Text("\(warnings.count - 6) additional files")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 2)
    }

    private func warningDetail(_ warning: MetadataReadWarning) -> String {
        let camera = warning.cameraName.map { " · \($0)" } ?? ""
        return "• \(warning.sourceURL.lastPathComponent)\(camera): \(warning.message)"
    }

    private func stageTwoDetail(_ result: StageTwoResult) -> String {
        "Renamed: \(result.renamedCount), Skipped: \(result.skippedCount)"
    }

    private func analysisDetail(_ result: StageOneResult) -> String {
        var countsByKind: [MediaKind: Int] = [:]
        for item in result.mediaItems {
            countsByKind[item.kind, default: 0] += 1
        }
        var pairCount = 0
        for shot in result.shots {
            var hasRaw = false
            var hasStill = false
            for item in shot.items {
                if item.kind == .raw { hasRaw = true }
                else if item.kind.isStillImage { hasStill = true }
            }
            if hasRaw && hasStill { pairCount += 1 }
        }

        var parts: [String] = []
        if pairCount > 0 { parts.append("RAW/Image pairs: \(pairCount)") }
        for kind in MediaKind.allCases {
            if let count = countsByKind[kind], count > 0 {
                let label: String
                switch kind {
                case .video: label = "Videos"
                default: label = kind.classificationFolderName
                }
                parts.append("\(label): \(count)")
            }
        }
        let summary = parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
        return "Total: \(result.mediaItems.count) files\(summary)"
    }
}
