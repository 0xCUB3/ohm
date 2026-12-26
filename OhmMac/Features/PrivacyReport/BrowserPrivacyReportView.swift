import SwiftUI

/// What Ohm blocked in a Space over the last 30 days, laid out as Safari's
/// Privacy Report window. The core keeps the counts; the window reads them as
/// it opens, and again whenever it comes forward or the Space's history
/// changes, which clearing takes them with.
struct BrowserPrivacyReportView: View {
    // MARK: - Types

    /// A website or a tracker, and beneath it what it met.
    private struct Row: Identifiable {
        let id: String
        let domain: String
        let related: Int
        let requests: Int
        let children: [Row]?

        init(_ entry: PrivacyReportEntry) {
            id = entry.domain
            domain = entry.domain
            related = entry.related.count
            requests = entry.requests
            children = entry.related.map { Row(domain: $0, of: entry.domain) }
        }

        private init(domain: String, of parent: String) {
            id = "\(parent)/\(domain)"
            self.domain = domain
            related = 0
            requests = 0
            children = nil
        }
    }

    private enum LoadState {
        case loading
        case loaded(PrivacyReport, BrowserSpaceRuntimeAssignment)
        case failed
    }

    private struct RefreshKey: Equatable {
        let assignment: BrowserSpaceRuntimeAssignment
        let isLocked: Bool
        let isActive: Bool
    }

    private enum Shown: Hashable {
        case websites
        case trackers
    }

    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel
    let access: BrowserSpaceAccessController
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadState = LoadState.loading
    @State private var list = Shown.websites
    @State private var order = [KeyPathComparator(\Row.related, order: .reverse)]

    private var isLocked: Bool { access.isLocked(space) }
    private var assignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }
    private var refreshKey: RefreshKey {
        RefreshKey(assignment: assignment, isLocked: isLocked, isActive: scenePhase == .active)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 28) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 60, weight: .regular))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Ohm prevents trackers from following you across websites.")
                    .font(.system(size: 21))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 44)
            .padding(.bottom, 44)

            Text("Last 30 days").foregroundStyle(.secondary).padding(.leading, 20).padding(.bottom, 8)
            if isLocked {
                ContentUnavailableView {
                    Label("Space Locked", systemImage: "lock.fill")
                } actions: {
                    SpaceUnlockButton(space: space, access: access)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch loadState {
                case .loading:
                    ProgressView()
                        .controlSize(.regular)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Loading")
                case .failed:
                    ContentUnavailableView {
                        Label("Couldn’t Load Report", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("Try Again", action: refresh)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let report, let loadedAssignment) where loadedAssignment != assignment:
                    ProgressView()
                        .controlSize(.regular)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Loading")
                case .loaded(let report, _) where report.trackers.isEmpty && report.websites.isEmpty:
                    ContentUnavailableView("No trackers blocked yet", systemImage: "shield")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let report, _):
                    summary(report)
                    table(report).padding(.top, 20)
                }
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 48)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: refreshKey) { refresh() }
        .onChange(of: space.history.entries.count) { refresh() }
    }

    // MARK: - Actions - Layout

    private func summary(_ report: PrivacyReport) -> some View {
        VStack(spacing: 15) {
            HStack(spacing: 15) {
                card("Trackers blocked") { Text(report.trackers.count, format: .number) }
                card("Websites that contacted trackers") {
                    Text(Double(report.contactedPercent) / 100, format: .percent)
                }
            }
            card("Most contacted tracker") {
                if let most = report.trackers.first {
                    Text("\(most.domain) was blocked on ^[\(most.related.count) website](inflect: true)")
                } else {
                    Text("No trackers blocked yet")
                }
            }
        }
    }

    private func card(_ title: LocalizedStringKey, @ViewBuilder value: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            value().font(.system(size: 21, weight: .bold)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func table(_ report: PrivacyReport) -> some View {
        let rows = (list == .websites ? report.websites : report.trackers).map(Row.init).sorted(using: order)
        return VStack(spacing: 0) {
            Picker("Show", selection: $list) {
                Text("Websites").tag(Shown.websites)
                Text("Trackers").tag(Shown.trackers)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 300)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background { Rectangle().fill(.quaternary.opacity(0.5)) }
            Table(rows, children: \.children, sortOrder: $order) {
                TableColumn(list == .websites ? "Website" : "Tracker", value: \.domain) { Text(verbatim: $0.domain) }
                TableColumn(list == .websites ? "Number of trackers" : "Seen on websites", value: \.related) { row in
                    if row.children != nil { Text(row.related, format: .number).monospacedDigit() }
                }
                .width(min: 130, ideal: 150, max: 180)
                TableColumn("Requests", value: \.requests) { row in
                    if row.children != nil { Text(row.requests, format: .number).monospacedDigit() }
                }
                .width(min: 70, ideal: 80, max: 100)
            }
            .id(list)
        }
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.quaternary) }
    }

    // MARK: - Actions - Report

    private func refresh() {
        let currentAssignment = assignment
        guard !isLocked else {
            loadState = .loading
            return
        }
        if case .loaded(_, let loadedAssignment) = loadState, loadedAssignment != currentAssignment {
            loadState = .loading
        }
        do {
            loadState = .loaded(
                try browser.core.query(
                    GetPrivacyReport(workspaceID: browser.family.workspaceID, spaceID: space.id)),
                currentAssignment)
        } catch {
            loadState = .failed
        }
    }
}
