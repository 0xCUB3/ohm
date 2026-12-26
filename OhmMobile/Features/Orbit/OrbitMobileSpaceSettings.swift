import SwiftUI

/// How long one Space keeps what it has, in Settings. The core offers the
/// choices, and asks first where one deletes older records.
struct OrbitMobileSpaceSettings: View {
    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController

    @Environment(\.dismiss) private var dismiss
    @State private var pendingChange: SettingsConfirmedCommit?

    // MARK: - Body

    var body: some View {
        // The menus come from a query, which observes nothing by itself.
        let _ = space.settings.browsingPreferences
        Form {
            if spaceAccess.isLocked(space) {
                OrbitSettingsLockedSpaceSection(
                    space: space, spaceAccess: spaceAccess,
                    description: "Unlock \(space.settings.name) to change its settings.")
            } else {
                Section {
                    menu(.keepsHistory, "Keep history", on: .privacy)
                    menu(.keepsArchivedTabs, "Keep archived tabs", on: .privacy)
                    menu(.keepsDownloadRecords, "Keep download list", on: .privacy)
                    menu(.currentTabCleanup, "Archive unused tabs", on: .browsing)
                }
                Section {
                    SpaceLockToggle(browser: browser, space: space)
                    if spaceAccess.canLock(space) {
                        Button("Lock Space", systemImage: "lock.fill") { spaceAccess.lock(space.id) }
                    }
                } footer: {
                    Text("Ohm locks this Space whenever you leave the app.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(space.settings.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirms($pendingChange) { browser.sendSpaceSettings($0.intent) }
        // A Space on its way out has nothing left to set.
        .onChange(of: browser.isDeleting(space.id), initial: true) { _, isDeleting in if isDeleting { dismiss() } }
    }

    // MARK: - Actions - Core Menus

    private func menu(
        _ item: SettingsItem, _ title: LocalizedStringResource, on tab: SettingsSpaceTab
    ) -> some View {
        let options = browser.settingsOptions(of: item, on: tab, in: space)
        return Picker(
            selection: Binding(
                get: { options.firstIndex(where: \.isSelected) },
                set: { if let index = $0 { options[index].select.perform(on: self) } })
        ) {
            ForEach(options.indices, id: \.self) { Text(verbatim: options[$0].title).tag(Optional($0)) }
        } label: {
            Text(title)
        }
    }
}

// MARK: - Commits

extension OrbitMobileSpaceSettings: SettingsCommitPerformer {
    func settingsImmediateCommit(_ value: SettingsImmediateCommit) { browser.sendSpaceSettings(value.intent) }

    func settingsConfirmedCommit(_ value: SettingsConfirmedCommit) { pendingChange = value }

    func settingsSequenceCommit(_ value: SettingsSequenceCommit) {
        for commit in value.commits { commit.perform(on: self) }
    }
}
