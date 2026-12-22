import SwiftUI

#if os(macOS)
    /// The extensions of one Space: what is on, what shows in the toolbar, and what each may do.
    struct BrowserEngineExtensionSettingsPane: View {
        // MARK: - Variables

        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController
        /// The one Space whose extensions the pane shows, or nil to pick one.
        var spaceID: UUID?
        @State private var selectedSpaceID: UUID?

        private var space: SpaceModel? { browser.spaceModel(spaceID ?? selectedSpaceID ?? browser.selectedSpaceID) }

        var body: some View {
            if #available(macOS 15.4, *), let store = browser.core.engines.webKitExtensions {
                Form {
                    if spaceID == nil, browser.spaceModels.count > 1 {
                        OrbitSettingsSpacePickerSection(spaces: browser.spaceModels, selection: $selectedSpaceID)
                    }
                    if let space, !spaceAccess.isLocked(space) {
                        WebKitExtensionList(browser: browser, space: space, store: store).id(space.profileID)
                    } else {
                        Text("Unlock this Space to see its extensions.").foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
                .onAppear { if selectedSpaceID == nil { selectedSpaceID = browser.selectedSpaceID } }
            } else {
                ContentUnavailableView(
                    "No Extensions",
                    systemImage: "puzzlepiece.extension",
                    description: Text("Extensions need macOS 15.4 or later.")
                )
            }
        }
    }

    @available(macOS 15.4, *)
    private struct WebKitExtensionList: View {
        // MARK: - Variables

        let browser: BrowserStore
        let space: SpaceModel
        let store: WebKitExtensionStore

        private var installed: [InstalledExtension] {
            browser.core.state.installedExtensions[.webKit]?[space.profileID] ?? []
        }

        var body: some View {
            Section {
                if installed.isEmpty { Text("No extensions").foregroundStyle(.secondary) }
                ForEach(installed) { item in row(item) }
            }
            .task { store.send(ListExtensions(spaceID: space.id, engine: .webKit)) }
            Section {
                Button("Open Chrome Web Store") {
                    store.openInBrowser(WebKitExtensionStorefront.address)
                }
            }
        }

        private func row(_ item: InstalledExtension) -> some View {
            let profile = store.profile(space.profileID)
            let web = profile?.contexts[item.id]?.webExtension
            let pinned = profile?.record(item.id)?.pinned == true
            return DisclosureGroup {
                ForEach(item.permissions, id: \.self) { Text(verbatim: $0).foregroundStyle(.secondary) }
                Toggle(
                    "Show in toolbar",
                    isOn: Binding(get: { pinned }, set: { store.change(item.id, $0 ? .pin : .unpin, in: space.id) }))
                HStack {
                    if item.optionsURL != nil {
                        Button("Extension Settings…") { store.openOptions(item.id, in: space) }
                    }
                    Spacer()
                    Button("Remove…", role: .destructive) { store.confirmRemoval(item.id, in: space) }
                }
            } label: {
                HStack(spacing: 10) {
                    WebKitExtensionIcon(image: web?.icon(for: CGSize(width: 64, height: 64)), size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.name)
                        Text(verbatim: item.version).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle(
                        "Enabled",
                        isOn: Binding(
                            get: { item.enabled },
                            set: { store.change(item.id, $0 ? .enable : .disable, in: space.id) })
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel(item.name)
                }
            }
        }
    }
#endif
