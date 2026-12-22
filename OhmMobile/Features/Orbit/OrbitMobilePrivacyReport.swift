import SwiftUI

/// What Ohm blocked in a Space over the last 30 days, as Safari's Privacy
/// Report lists it. The core keeps the counts.
struct OrbitMobilePrivacyReport: View {
    // MARK: - Types

    private enum Shown: Hashable {
        case websites
        case trackers
    }

    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel

    @State private var report: PrivacyReport?
    @State private var list = Shown.websites

    // MARK: - Body

    var body: some View {
        List {
            if let report {
                Section {
                    LabeledContent("Trackers blocked") { Text(report.trackers.count, format: .number) }
                    LabeledContent("Websites that contacted trackers") {
                        Text(Double(report.contactedPercent) / 100, format: .percent)
                    }
                    if let most = report.trackers.first {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Most contacted tracker")
                            Text("\(most.domain) was blocked on \(most.related.count) websites")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text("Last 30 days")
                } footer: {
                    Text("Ohm prevents trackers from following you across websites.")
                }
                entries(list == .websites ? report.websites : report.trackers)
            }
        }
        .navigationTitle("Privacy Report")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            report = try? browser.core.query(
                GetPrivacyReport(workspaceID: browser.family.workspaceID, spaceID: space.id))
        }
    }

    // MARK: - Actions - Sections

    /// Each website with the trackers it met, or each tracker with the
    /// websites it was on.
    private func entries(_ entries: [PrivacyReportEntry]) -> some View {
        Section {
            Picker("Show", selection: $list) {
                Text("Websites").tag(Shown.websites)
                Text("Trackers").tag(Shown.trackers)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .listRowSeparator(.hidden)
            if entries.isEmpty { Text("No trackers blocked yet").foregroundStyle(.secondary) }
            ForEach(entries.sorted { $0.related.count > $1.related.count }, id: \.domain) { entry in
                DisclosureGroup {
                    ForEach(entry.related, id: \.self) { domain in
                        Text(verbatim: domain).font(.subheadline).foregroundStyle(.secondary)
                    }
                } label: {
                    LabeledContent {
                        Text(entry.related.count, format: .number).monospacedDigit()
                    } label: {
                        Text(verbatim: entry.domain).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
        }
    }
}
