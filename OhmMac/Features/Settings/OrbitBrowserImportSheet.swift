import SwiftUI

/// Picks an installed macOS browser and profile, reads it through the core, and imports its Spaces.
struct OrbitBrowserImportSheet: View {
    // MARK: - Types

    private enum Phase: Equatable {
        case loading
        case empty
        case ready
        case importing
        case completed(tabCount: Int, spaceCount: Int, sourceTitle: String)
    }

    // MARK: - Variables

    let browser: BrowserStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .loading
    @State private var sources: [ImportSource] = []
    @State private var selectedSource: ImportSource?
    @State private var profiles: [InstalledImportProfile] = []
    @State private var selectedProfileID: String?
    @State private var isLoadingProfiles = false
    @State private var failure: String?

    private var selectedProfile: InstalledImportProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    private var canImport: Bool {
        phase == .ready && !isLoadingProfiles && selectedSource != nil && selectedProfile != nil
    }

    // MARK: - Body

    var body: some View {
        OrbitSettingsSheet(height: nil) {
            VStack(alignment: .leading, spacing: 12) {
                switch phase {
                case .completed(let tabCount, let spaceCount, let sourceTitle):
                    completionView(tabCount: tabCount, spaceCount: spaceCount, sourceTitle: sourceTitle)
                        .transition(OhmMotion.inPlaceTransition)
                default:
                    selectionView
                }
                OrbitSettingsCaption(failure: failure)
            }
            .animation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: phase)
        } actions: {
            if case .completed = phase {
                EmptyView()
            } else {
                Button("Import", action: startImport)
                    .disabled(!canImport)
                if phase == .loading || phase == .importing || isLoadingProfiles {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .task { await loadSources() }
    }

    private var selectionView: some View {
        VStack(alignment: .leading, spacing: 12) {
            List(selection: Binding(get: { selectedSource?.tag }, set: selectSource(tag:))) {
                ForEach(sources, id: \.tag) { source in
                    HStack(spacing: 8) {
                        Image(systemName: source.symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text(verbatim: source.title)
                        Spacer()
                    }
                    .tag(source.tag)
                    .padding(.vertical, 2)
                }
            }
            .orbitSettingsList(empty: emptyMessage)
            .frame(height: 220)

            if profiles.count > 1 {
                OrbitSettingsRow("Profile") {
                    Picker("Profile", selection: $selectedProfileID) {
                        ForEach(profiles, id: \.id) { profile in
                            Text(verbatim: profile.name).tag(Optional(profile.id))
                        }
                    }
                    .labelsHidden()
                    .orbitSettingsPopUpWidth(220)
                }
                .disabled(phase == .importing)
            }
        }
    }

    private func completionView(tabCount: Int, spaceCount: Int, sourceTitle: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(OhmStatusTone.success.color)
            Text(verbatim: Self.completionSummary(tabCount: tabCount, spaceCount: spaceCount, sourceTitle: sourceTitle))
                .font(.headline)
            Spacer()
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }

    private var emptyMessage: LocalizedStringResource? {
        switch phase {
        case .loading: "Finding browsers…"
        case .empty: "No other browsers found"
        case .ready, .importing, .completed: nil
        }
    }

    // MARK: - Actions - Loading

    private func loadSources() async {
        phase = .loading
        failure = nil
        let core = browser.core
        let outcome = await Task.detached(priority: .userInitiated) {
            Result { try core.query(InstalledImportSources()) }
        }.value
        switch outcome {
        case .success(let found):
            sources = found
            guard let first = found.first else {
                selectedSource = nil
                profiles = []
                selectedProfileID = nil
                phase = .empty
                return
            }
            selectedSource = first
            phase = .ready
            await loadProfiles(for: first)
        case .failure(let error):
            sources = []
            selectedSource = nil
            profiles = []
            selectedProfileID = nil
            phase = .empty
            failure = Self.errorMessage(error)
        }
    }

    private func selectSource(tag: Int?) {
        guard phase != .importing else { return }
        let next = tag.flatMap { id in sources.first { $0.tag == id } }
        guard next != selectedSource else { return }
        selectedSource = next
        profiles = []
        selectedProfileID = nil
        failure = nil
        guard let next else { return }
        Task { await loadProfiles(for: next) }
    }

    private func loadProfiles(for source: ImportSource) async {
        isLoadingProfiles = true
        failure = nil
        let core = browser.core
        let outcome = await Task.detached(priority: .userInitiated) {
            Result { try core.query(InstalledImportProfiles(source: source)) }
        }.value
        guard selectedSource == source else { return }
        isLoadingProfiles = false
        switch outcome {
        case .success(let found):
            profiles = found
            selectedProfileID = found.first?.id
            if found.isEmpty {
                failure = String(localized: "No readable profiles found for \(source.title).")
            }
        case .failure(let error):
            profiles = []
            selectedProfileID = nil
            failure = Self.errorMessage(error)
        }
    }

    // MARK: - Actions - Importing

    private func startImport() {
        guard canImport, let source = selectedSource, let profile = selectedProfile else { return }
        phase = .importing
        failure = nil
        let core = browser.core
        let workspaceID = browser.family.workspaceID
        let windowID = browser.windowID
        Task {
            let read = await Task.detached(priority: .userInitiated) {
                Result { try core.query(ReadInstalledImport(source: source, profileID: profile.id)) }
            }.value
            switch read {
            case .failure(let error):
                failure = Self.errorMessage(error)
                phase = .ready
            case .success(let imported):
                do {
                    let changes = try core.send(
                        ImportSpaces(
                            workspaceID: workspaceID,
                            windowID: windowID,
                            spaces: imported.spaces.map(\.seed)
                        )
                    )
                    let reportedTabs = changes.compactMap(\.tabsImported).reduce(0) { $0 + $1.tabs.count }
                    let tabCount =
                        reportedTabs > 0 ? reportedTabs : imported.spaces.reduce(0) { $0 + $1.tabs.count }
                    phase = .completed(
                        tabCount: tabCount,
                        spaceCount: imported.spaces.count,
                        sourceTitle: source.title
                    )
                } catch {
                    failure = Self.errorMessage(error)
                    phase = .ready
                }
            }
        }
    }

    private static func completionSummary(tabCount: Int, spaceCount: Int, sourceTitle: String) -> String {
        if spaceCount > 1 {
            return tabCount == 1
                ? String(localized: "Imported 1 tab in \(spaceCount) Spaces from \(sourceTitle)")
                : String(localized: "Imported \(tabCount) tabs in \(spaceCount) Spaces from \(sourceTitle)")
        }
        return tabCount == 1
            ? String(localized: "Imported 1 tab from \(sourceTitle)")
            : String(localized: "Imported \(tabCount) tabs from \(sourceTitle)")
    }

    private static func errorMessage(_ error: any Error) -> String {
        (error as? Rejection)?.explanation ?? error.localizedDescription
    }
}
