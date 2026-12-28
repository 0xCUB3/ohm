import SwiftUI

/// Which side of a Space's Privacy Report is listed.
enum OrbitPrivacyReportSection: Hashable {
    case websites
    case trackers
}

/// Loads a Space's 30-day Privacy Report and renders its shared loading, failure, and empty states.
struct OrbitPrivacyReportContent<Content: View>: View {
    // MARK: - Types

    private enum LoadState {
        case loading
        case loaded(PrivacyReport, BrowserSpaceRuntimeAssignment)
        case failed
    }

    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel
    var reloadTrigger: AnyHashable = 0
    @ViewBuilder let content: (PrivacyReport) -> Content

    @State private var loadState = LoadState.loading

    private var assignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }

    // MARK: - Body

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading")
            case .failed:
                ContentUnavailableView {
                    Label("Couldn’t Load Report", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Try Again", action: refresh)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(_, let loadedAssignment) where loadedAssignment != assignment:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading")
            case .loaded(let report, _) where report.trackers.isEmpty && report.websites.isEmpty:
                ContentUnavailableView("No trackers blocked yet", systemImage: "shield")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let report, _):
                content(report)
            }
        }
        .task(id: reloadTrigger) { refresh() }
        .onChange(of: assignment) { refresh() }
        .onChange(of: space.history.entries.count) { refresh() }
    }

    // MARK: - Actions

    private func refresh() {
        let currentAssignment = assignment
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
