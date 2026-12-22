import SwiftUI

#if os(macOS)
    /// The extensions of one Space, laid out as Safari's: which are on at the left, and what the chosen one is and
    /// may do at the right.
    struct BrowserEngineExtensionSettingsPane: View {
        // MARK: - Variables

        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController
        /// The one Space whose extensions the pane shows, or nil to pick one.
        var spaceID: UUID?
        @State private var selectedSpaceID: UUID?
        @State private var selectedExtensionID = ""

        private var space: SpaceModel? {
            browser.spaceModel(spaceID ?? selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
        }

        var body: some View {
            if #available(macOS 15.4, *), let store = browser.core.engines.webKitExtensions, let space {
                OrbitSettingsListDetail {
                    if spaceAccess.isLocked(space) {
                        List {}
                    } else {
                        WebKitExtensionList(
                            browser: browser, space: space, store: store, selectedID: $selectedExtensionID)
                    }
                } detail: {
                    if spaceAccess.isLocked(space) {
                        VStack {
                            OrbitSettingsLockedSpaceSection(
                                space: space, spaceAccess: spaceAccess,
                                description: "Unlock \(space.settings.name) to see its extensions.")
                        }
                    } else {
                        WebKitExtensionDetail(
                            browser: browser, space: space, store: store, selectedID: selectedExtensionID)
                    }
                } footer: {
                    if spaceID == nil, browser.spaceModels.count > 1 {
                        Picker("Space:", selection: Binding(get: { space.id }, set: { selectedSpaceID = $0 })) {
                            ForEach(browser.spaceModels) { Text(verbatim: $0.settings.name).tag($0.id) }
                        }
                        .fixedSize()
                    }
                }
                .onChange(of: space.id) { selectedExtensionID = "" }
            } else {
                ContentUnavailableView(
                    "No Extensions",
                    systemImage: "puzzlepiece.extension",
                    description: Text("Extensions need macOS 15.4 or later.")
                )
            }
        }
    }

    /// Add Extensions, which the empty identifier stands for, over the installed extensions and whether each is on.
    @available(macOS 15.4, *)
    private struct WebKitExtensionList: View {
        // MARK: - Static Variables

        private static let rowHeight: CGFloat = 32

        // MARK: - Variables

        let browser: BrowserStore
        let space: SpaceModel
        let store: WebKitExtensionStore
        @Binding var selectedID: String

        private var installed: [InstalledExtension] {
            browser.core.state.installedExtensions[.webKit]?[space.profileID] ?? []
        }

        var body: some View {
            List(selection: Binding(get: { selectedID }, set: { selectedID = $0 ?? "" })) {
                Label("Add Extensions", systemImage: "puzzlepiece.extension.fill")
                    .listItemTint(.monochrome)
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                    .listRowSeparator(.hidden)
                    .tag("")
                if !installed.isEmpty {
                    Section("Installed") {
                        ForEach(installed) { row($0) }
                    }
                }
            }
            .task(id: space.id) { store.send(ListExtensions(spaceID: space.id, engine: .webKit)) }
        }

        private func row(_ item: InstalledExtension) -> some View {
            HStack(spacing: 8) {
                Toggle(
                    item.name,
                    isOn: Binding(
                        get: { item.enabled },
                        set: { store.change(item.id, $0 ? .enable : .disable, in: space.id) })
                )
                .labelsHidden()
                .disabled(!item.changeable)
                WebKitExtensionIcon(item: item, store: store, profileID: space.profileID, size: 24)
                Text(verbatim: item.name).lineLimit(1)
            }
            .frame(height: Self.rowHeight)
            .listRowSeparator(.hidden)
        }
    }

    /// What the chosen extension is and may do, or the way to more of them.
    @available(macOS 15.4, *)
    private struct WebKitExtensionDetail: View {
        // MARK: - Variables

        let browser: BrowserStore
        let space: SpaceModel
        let store: WebKitExtensionStore
        let selectedID: String
        @State private var removing: InstalledExtension?

        private var selected: InstalledExtension? {
            browser.core.state.installedExtensions[.webKit]?[space.profileID]?.first { $0.id == selectedID }
        }

        var body: some View {
            Group {
                if let selected { detail(selected) } else { addExtensions }
            }
            .confirmationDialog(
                "Uninstall “\(removing?.name ?? "")”?", isPresented: .isPresent($removing), titleVisibility: .visible,
                presenting: removing
            ) { item in
                Button("Uninstall", role: .destructive) { store.change(item.id, .remove, in: space.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its settings and data are removed too.")
            }
        }

        // MARK: - Actions - Content

        private var addExtensions: some View {
            VStack(spacing: 24) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text("Get extensions that block ads, fill in passwords and more.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
                Button("Browse Extensions") { store.openInBrowser(WebKitExtensionStorefront.address) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }

        private func detail(_ item: InstalledExtension) -> some View {
            let isPinned = store.profile(space.profileID)?.record(item.id)?.pinned == true
            return ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 12) {
                        WebKitExtensionIcon(item: item, store: store, profileID: space.profileID, size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(item.name) \(item.version)").font(.headline)
                            Text(verbatim: item.description).foregroundStyle(.secondary)
                        }
                    }
                    if !item.permissions.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Permissions").font(.headline)
                            ForEach(item.permissions, id: \.self) { Text(verbatim: $0) }
                        }
                    }
                    Toggle(
                        "Show in toolbar",
                        isOn: Binding(
                            get: { isPinned }, set: { store.change(item.id, $0 ? .pin : .unpin, in: space.id) }))
                    HStack {
                        if item.optionsURL != nil {
                            Button("Settings…") { store.openOptions(item.id, in: space) }
                        }
                        Button("Uninstall…") { removing = item }.disabled(!item.changeable)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(OrbitSettingsMetrics.margin)
            }
        }
    }

    @available(macOS 15.4, *)
    extension WebKitExtensionIcon {
        fileprivate init(item: InstalledExtension, store: WebKitExtensionStore, profileID: UUID, size: CGFloat) {
            let web = store.profile(profileID)?.contexts[item.id]?.webExtension
            self.init(image: web?.icon(for: CGSize(width: size * 2, height: size * 2)), size: size)
        }
    }
#endif
