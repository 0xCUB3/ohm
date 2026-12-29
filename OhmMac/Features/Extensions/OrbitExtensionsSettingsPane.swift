import SwiftUI

/// The extensions of one Space, laid out as Safari's: which are on at the left, and what the chosen one is and may do
/// at the right. They are the same whichever engine shows a page.
struct OrbitExtensionsSettingsPane: View {
    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    @State private var selectedSpaceID: UUID?
    @State private var selectedExtensionID = ""

    private var space: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    var body: some View {
        if let extensions = browser.core.engines.macExtensions, let space {
            OrbitSettingsListDetail {
                if spaceAccess.isLocked(space) {
                    List {}
                } else {
                    ExtensionList(space: space, extensions: extensions, selectedID: $selectedExtensionID).id(space.id)
                }
            } detail: {
                if spaceAccess.isLocked(space) {
                    VStack {
                        OrbitSettingsLockedSpaceSection(
                            space: space, spaceAccess: spaceAccess,
                            description: "Unlock \(space.settings.name) to see its extensions.")
                    }
                } else if let item = extensions.installed(in: space).first(where: { $0.id == selectedExtensionID }) {
                    ExtensionDetail(browser: browser, space: space, extensions: extensions, item: item).id(item.id)
                } else {
                    AddExtensions(extensions: extensions)
                }
            } footer: {
                if browser.spaceModels.count > 1 {
                    Picker("Space:", selection: Binding(get: { space.id }, set: { selectedSpaceID = $0 })) {
                        ForEach(browser.spaceModels) { Text(verbatim: $0.settings.name).tag($0.id) }
                    }
                    .fixedSize()
                }
            }
            .onChange(of: space.id) { selectedExtensionID = "" }
        } else {
            ContentUnavailableView(
                "No Extensions", systemImage: "puzzlepiece.extension",
                description: Text("Extensions need macOS 15.4 or later."))
        }
    }
}

/// Add Extensions, which the empty identifier stands for, over the installed extensions and whether each is on. Their
/// order is the toolbar's.
private struct ExtensionList: View {
    // MARK: - Static Variables

    private static let rowHeight: CGFloat = 32

    // MARK: - Variables

    let space: SpaceModel
    let extensions: BrowserExtensions
    @Binding var selectedID: String
    @State private var search = ""

    var body: some View {
        let installed = extensions.installed(in: space)
        let canSearch = installed.count > 6
        let query = canSearch ? search.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        VStack(spacing: 0) {
            if canSearch {
                OrbitSettingsSearchField(text: $search).padding(8)
            }
            List(selection: Binding(get: { selectedID }, set: { selectedID = $0 ?? "" })) {
                Label("Add Extensions", systemImage: "puzzlepiece.extension.fill")
                    .listItemTint(.monochrome)
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                    .listRowSeparator(.hidden)
                    .tag("")
                if !installed.isEmpty {
                    Section("Installed") {
                        if query.isEmpty {
                            ForEach(installed) { row($0) }
                                .onMove { source, destination in
                                    guard let index = source.first else { return }
                                    let before =
                                        installed.indices.contains(destination) ? installed[destination].id : nil
                                    extensions.move(installed[index].id, before: before, in: space)
                                }
                        } else {
                            ForEach(installed.filter { $0.name.localizedCaseInsensitiveContains(query) }) { row($0) }
                        }
                    }
                }
            }
        }
        .onChange(of: canSearch) { search = "" }
        .task(id: space.id) { extensions.list(space) }
    }

    private func row(_ item: InstalledExtension) -> some View {
        HStack(spacing: 8) {
            Toggle(
                item.name,
                isOn: Binding(
                    get: { item.enabled }, set: { extensions.change(item, $0 ? .enable : .disable, in: space) })
            )
            .labelsHidden()
            .disabled(!item.changeable)
            BrowserExtensionIcon(image: extensions.icon(of: item), size: 24)
            Text(verbatim: item.name).lineLimit(1)
        }
        .frame(height: Self.rowHeight)
        .listRowSeparator(.hidden)
        .task(id: item.version) { await extensions.loadIcon(of: item, in: space) }
    }
}

/// The way to more extensions, while none is chosen.
private struct AddExtensions: View {
    let extensions: BrowserExtensions

    var body: some View {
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
            Button("Browse Extensions") { extensions.openInBrowser(BrowserExtensions.storeAddress) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

/// What the chosen extension is and may do.
private struct ExtensionDetail: View {
    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel
    let extensions: BrowserExtensions
    let item: InstalledExtension
    @State private var isRemoving = false

    /// The engines that run the extension.
    private var engines: [EngineKind] {
        extensions.places.map(\.engine).filter { !item.unavailableEngines.contains($0) }
    }

    /// The engines that can't, of those that show pages.
    private var unavailable: [String] {
        item.unavailableEngines.map { String(localized: $0.title) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    BrowserExtensionIcon(image: extensions.icon(of: item), size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(item.name) \(item.version)").font(.headline)
                        Text(verbatim: item.description).foregroundStyle(.secondary)
                    }
                }
                if !unavailable.isEmpty {
                    Label(
                        "Doesn’t work in pages that use \(unavailable.formatted(.list(type: .or))).",
                        systemImage: "info.circle"
                    )
                    .foregroundStyle(.secondary)
                }
                if !item.permissions.isEmpty {
                    GroupBox("Permissions") {
                        VStack(alignment: .leading, spacing: 6) {
                            ExtensionPermissionRows(permissions: item.permissions)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let access = item.siteAccess {
                    ExtensionSites(access: access) { extensions.setSites($0, of: item, in: space) }
                        .disabled(!item.changeable)
                }
                Toggle(
                    "Show in toolbar",
                    isOn: Binding(
                        get: { item.pinned }, set: { extensions.change(item, $0 ? .pin : .unpin, in: space) }))
                buttons
                if engines.count > 1, item.optionsURL != nil {
                    Text("An extension’s own settings and sign-ins are separate in each engine.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OrbitSettingsMetrics.margin)
        }
        .confirmationDialog("Uninstall “\(item.name)”?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Uninstall", role: .destructive) { extensions.change(item, .remove, in: space) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its settings and data are removed too.")
        }
    }

    // MARK: - Actions - Content

    private var buttons: some View {
        HStack {
            if item.optionsURL != nil {
                if engines.count > 1 {
                    Menu("Settings") {
                        ForEach(engines, id: \.self) { engine in
                            Button("In \(String(localized: engine.title))…", systemImage: "gearshape") {
                                extensions.openOptions(item, in: space, engine: engine)
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                    .fixedSize()
                } else {
                    Button("Settings…") { extensions.openOptions(item, in: space, page: nil) }
                }
            }
            if extensions.holdsUpdate(of: item, in: space) {
                Button("Update…") { Task { await extensions.install(item.id, in: space.id) } }
            }
            copyMenu
            Button("Uninstall…", role: .destructive) { isRemoving = true }.disabled(!item.changeable)
        }
    }

    /// Adds the extension to another Space, which keeps its own data.
    @ViewBuilder
    private var copyMenu: some View {
        let spaces = extensions.destinations(for: item, from: space).compactMap(browser.spaceModel)
        if !spaces.isEmpty {
            Menu("Add to Space") {
                ForEach(spaces) { other in
                    Button(other.settings.name, systemImage: other.settings.symbol.nilIfEmpty ?? "circle.grid.2x2") {
                        Task { await extensions.install(item.id, in: other.id) }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
            .fixedSize()
        }
    }
}

/// Where the extension may use websites, in every engine.
private struct ExtensionSites: View {
    // MARK: - Variables

    let access: ExtensionSiteAccess
    let choose: (ExtensionSiteAccess) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(
                "Use on:",
                selection: Binding(
                    get: { access.onlyOnSites },
                    set: { choose(ExtensionSiteAccess(onlyOnSites: $0, sites: $0 ? access.sites : [])) })
            ) {
                Text("Every website it asks for").tag(false)
                Text("Only websites I allow").tag(true)
            }
            .fixedSize()
            if access.onlyOnSites {
                ExtensionSiteEntry(access: access, choose: choose)
            }
            ForEach(access.sites, id: \.self) { site in
                HStack(spacing: 6) {
                    Text(verbatim: site).lineLimit(1).truncationMode(.middle)
                    Button("Stop Allowing", systemImage: "minus.circle") {
                        choose(ExtensionSiteAccess(onlyOnSites: true, sites: access.sites.filter { $0 != site }))
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Stop Allowing \(site)")
                    .help("Stop allowing on \(site)")
                }
            }
        }
    }
}
