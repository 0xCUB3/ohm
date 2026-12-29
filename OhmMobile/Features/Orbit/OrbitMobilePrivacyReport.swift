import SwiftUI

/// What Ohm blocked in a Space over the last 30 days, as Safari's Privacy
/// Report lists it. The core keeps the counts.
struct OrbitMobilePrivacyReport: View {
    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel

    @State private var list = OrbitPrivacyReportSection.websites

    // MARK: - Body

    var body: some View {
        OrbitPrivacyReportContent(browser: browser, space: space) { report in
            List {
                Section {
                    LabeledContent("Trackers blocked") { Text(report.trackers.count, format: .number) }
                    LabeledContent("Websites that contacted trackers") {
                        Text(Double(report.contactedPercent) / 100, format: .percent)
                    }
                    if let most = report.trackers.first {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Most contacted tracker")
                            Text("\(most.domain) was blocked on ^[\(most.related.count) website](inflect: true)")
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
    }

    // MARK: - Actions - Sections

    /// Each website with the trackers it met, or each tracker with the
    /// websites it was on.
    private func entries(_ entries: [PrivacyReportEntry]) -> some View {
        Section {
            Picker("Show", selection: $list) {
                Text("Websites").tag(OrbitPrivacyReportSection.websites)
                Text("Trackers").tag(OrbitPrivacyReportSection.trackers)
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
