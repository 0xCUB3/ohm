import SwiftUI
import UniformTypeIdentifiers

/// What one Space keeps and where its downloads go: the settings Safari has in General for the whole browser.
struct OrbitSpaceBrowsingRows: View {
    // MARK: - Types

    private enum DownloadPlace: Hashable {
        case downloads
        case chosenFolder
        case asks
        case other
    }

    // MARK: - Static Variables

    static let controlWidth: CGFloat = 240

    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel

    @State private var pendingChange: SettingsConfirmedCommit?
    @State private var choosesFolder = false
    @State private var folderFailure: String?
    private let downloads = BrowserPlatformDownloadPreferences.shared

    var body: some View {
        // The menus come from a query, which observes nothing by itself.
        let _ = space.settings.browsingPreferences
        coreMenu(.keepsHistory, "Keep history", on: .privacy)
            .orbitSettingsGroup()
            .confirmationDialog(
                pendingChange?.title ?? "", isPresented: .isPresent($pendingChange), titleVisibility: .visible,
                presenting: pendingChange
            ) { change in
                Button(change.confirmTitle, role: change.isDestructive ? .destructive : nil) {
                    browser.sendSpaceSettings(change.intent)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: $0.message)
            }
        coreMenu(.keepsArchivedTabs, "Keep archived tabs", on: .privacy)
        coreMenu(.currentTabCleanup, "Archive unused tabs", on: .browsing)

        OrbitSettingsPopUp("Download location", selection: downloadPlace, width: Self.controlWidth) {
            folder(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first, name: "Downloads")
                .tag(DownloadPlace.downloads)
            if let name = downloads.directoryDisplayName(for: space.id) {
                folder(downloads.directoryURL(for: space.id), name: name).tag(DownloadPlace.chosenFolder)
            }
            Text("Ask for Each Download").tag(DownloadPlace.asks)
            Divider()
            Text("Other…").tag(DownloadPlace.other)
        }
        .orbitSettingsGroup()
        .fileImporter(isPresented: $choosesFolder, allowedContentTypes: [.folder]) { chooseFolder($0) }
        OrbitSettingsCaption(failure: folderFailure)
        coreMenu(.keepsDownloadRecords, "Keep download list", on: .privacy)
    }

    // MARK: - Actions - Core Menus

    /// A pop-up of `item`'s choices as the core offers them for the Space on `tab`. A choice that deletes older
    /// records asks first, in the core's words.
    private func coreMenu(
        _ item: SettingsItem, _ title: LocalizedStringResource, on tab: SettingsSpaceTab
    ) -> some View {
        let options = options(of: item, on: tab)
        return OrbitSettingsPopUp(
            title,
            selection: Binding(
                get: { options.firstIndex(where: \.isSelected) },
                set: { if let index = $0 { options[index].select.perform(on: self) } }
            ),
            width: Self.controlWidth
        ) {
            ForEach(options.indices, id: \.self) { Text(verbatim: options[$0].title).tag(Optional($0)) }
        }
    }

    private func options(of item: SettingsItem, on tab: SettingsSpaceTab) -> [SettingsOption] {
        let page = try? browser.core.query(
            SettingsSpaceTabContent(
                tab: tab, workspaceID: browser.family.workspaceID, spaceID: space.id, systemFeatures: []))
        let row = page?.sections.lazy.flatMap(\.rows).first { $0.item == item }
        guard case .settingsMenuControl(let menu) = row?.control else { return [] }
        return menu.options
    }

    // MARK: - Actions - Downloads

    private var downloadPlace: Binding<DownloadPlace> {
        Binding {
            if downloads.asksWhereToSave(for: space.id) { return .asks }
            return downloads.directoryDisplayName(for: space.id) == nil ? .downloads : .chosenFolder
        } set: { place in
            if place == .other {
                choosesFolder = true
                return
            }
            downloads.setAsksWhereToSave(place == .asks, for: space.id)
            if place == .downloads { downloads.clearDirectory(for: space.id) }
        }
    }

    private func chooseFolder(_ result: Result<URL, any Error>) {
        do {
            try downloads.rememberDirectory(result.get(), for: space.id)
            downloads.setAsksWhereToSave(false, for: space.id)
            folderFailure = nil
        } catch {
            folderFailure = error.localizedDescription
        }
    }

    private func folder(_ url: URL?, name: String) -> some View {
        Label {
            Text(verbatim: name)
        } icon: {
            if let url { Image(nsImage: icon(of: url)) }
        }
        .labelStyle(.titleAndIcon)
    }

    private func icon(of url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}

// MARK: - Commits

extension OrbitSpaceBrowsingRows: SettingsCommitPerformer {
    func settingsImmediateCommit(_ value: SettingsImmediateCommit) { browser.sendSpaceSettings(value.intent) }

    func settingsConfirmedCommit(_ value: SettingsConfirmedCommit) { pendingChange = value }

    func settingsSequenceCommit(_ value: SettingsSequenceCommit) {
        for commit in value.commits { commit.perform(on: self) }
    }
}

// MARK: - Name

/// A Space's name, saved as the field gives up focus or goes away.
struct OrbitSpaceNameField: View {
    // MARK: - Variables

    let name: String
    let save: (String) -> Void

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Space Name", text: $draft)
            .labelsHidden()
            .frame(width: OrbitSpaceBrowsingRows.controlWidth)
            .focused($isFocused)
            .onSubmit { save(draft) }
            .onChange(of: isFocused) { if !isFocused { save(draft) } }
            .onChange(of: name, initial: true) { draft = name }
            .onDisappear { save(draft) }
    }
}
