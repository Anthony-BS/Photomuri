import SwiftUI

struct TimeZoneReviewView: View {
    private enum Choice: String, CaseIterable, Identifiable {
        case recorded
        case override

        var id: String { rawValue }

        var title: String {
            switch self {
            case .recorded:
                return "Use Recorded Time Zone"
            case .override:
                return "Change Time Zone"
            }
        }
    }

    let summaries: [CaptureTimeZoneSummary]
    let referenceDate: Date
    @Binding var selectedTimeZoneIdentifier: String
    @Binding var applyDaylightSavingTime: Bool
    let onCancel: () -> Void
    let onUseRecordedTimeZone: () -> Void
    let onUseSelectedTimeZone: () -> Void

    @State private var choice: Choice = .recorded
    @State private var searchText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Review Capture Time Zone")
                    .font(.title2)
                    .fontWeight(.semibold)
                Text("Review the time zones recorded in your files before continuing.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(summaries) { summary in
                        HStack {
                            Text(timeZoneSummaryTitle(summary))
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(timeZoneSummaryTitle(summary))
                            Spacer()
                            Text(fileCountDescription(summary))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(max(summaries.count, 1)) * 24, 96))
            .padding(12)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 12) {
                Picker("Time Zone Handling", selection: $choice) {
                    ForEach(Choice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Toggle("Apply DST", isOn: $applyDaylightSavingTime)
                    .fixedSize()
                    .disabled(choice == .recorded)
                    .help("Applies daylight saving time on the capture date. Turn off to use the selected city's standard time.")
            }

            if choice == .override {
                TextField("Search Cities or Countries (e.g. Seoul, Korea, USA)", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if filteredTimeZones.isEmpty {
                            Text("No matching cities.")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        }
                        ForEach(filteredTimeZones) { entry in
                            HStack(spacing: 8) {
                                Button {
                                    selectedTimeZoneIdentifier = entry.preferredIdentifier(keeping: selectedTimeZoneIdentifier)
                                } label: {
                                    HStack {
                                        Image(systemName: entry.contains(identifier: selectedTimeZoneIdentifier)
                                              ? "checkmark.circle.fill" : "circle")
                                        Text(entry.displayName(on: referenceDate, applyDST: applyDaylightSavingTime))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Menu {
                                    ForEach(entry.locations) { city in
                                        Button {
                                            selectedTimeZoneIdentifier = city.identifier
                                        } label: {
                                            if city.identifier == selectedTimeZoneIdentifier {
                                                Label(entry.cityName(city, on: referenceDate, applyDST: applyDaylightSavingTime), systemImage: "checkmark")
                                            } else {
                                                Text(entry.cityName(city, on: referenceDate, applyDST: applyDaylightSavingTime))
                                            }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .accessibilityLabel("Choose City")
                                .help("Cities with the same UTC offset may have different DST rules. Choose the capture city.")
                            }
                            .padding(.vertical, 5)
                        }
                    }
                }
                .frame(height: 180)
                .padding(.horizontal, 8)
                .background(Color.secondary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Text("Selected: \(selectedTimeZoneDisplayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("*: Daylight saving time is applied on the preview capture date.\nSearch works offline. Each file uses its own capture date.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link("City data: GeoNames (CC BY 4.0)", destination: URL(string: "https://www.geonames.org/")!)
                    .font(.caption2)
            } else {
                Text("Uses the capture time and time zone recorded by the camera.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("Cancel", action: onCancel)
                Spacer()
                Button("Continue") {
                    if choice == .recorded {
                        onUseRecordedTimeZone()
                    } else {
                        onUseSelectedTimeZone()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 660)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var filteredTimeZones: [TimeZoneOffsetGroup] {
        TimeZoneCatalog.offsetGroups(matching: searchText, on: referenceDate, applyDST: applyDaylightSavingTime)
    }

    private var selectedTimeZoneDisplayName: String {
        if let entry = TimeZoneCatalog.entry(for: selectedTimeZoneIdentifier) {
            return entry.displayName(on: referenceDate, applyDST: applyDaylightSavingTime)
        }
        return selectedTimeZoneIdentifier
    }

    private func timeZoneSummaryTitle(
        _ summary: CaptureTimeZoneSummary
    ) -> String {
        guard let seconds = summary.offsetSeconds else {
            return "No Time Zone Recorded"
        }

        let sign = seconds < 0 ? "−" : "+"
        let absolute = abs(seconds)
        let hours = absolute / 3600
        let minutes = (absolute % 3600) / 60
        let cities = TimeZoneCatalog.cityExamples(
            forOffset: seconds,
            on: referenceDate
        )
        return String(
            format: "UTC %@%02d:%02d%@",
            sign,
            hours,
            minutes,
            cities.isEmpty ? "" : " (\(cities))"
        )
    }

    private func fileCountDescription(
        _ summary: CaptureTimeZoneSummary
    ) -> String {
        var parts: [String] = []
        if summary.imageCount > 0 {
            parts.append("Photos/RAW: \(summary.imageCount)")
        }
        if summary.videoCount > 0 {
            parts.append("Videos: \(summary.videoCount)")
        }
        return parts.joined(separator: " · ")
    }
}
