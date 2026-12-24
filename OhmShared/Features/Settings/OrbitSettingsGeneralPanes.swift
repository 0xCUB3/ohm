import OhmCore
import SwiftUI

// MARK: - General

struct OrbitGeneralSettingsPane: View {
    // MARK: - Types

    private struct LegacyRowLayoutPreference: Decodable {
        let workingShelfEnabled: Bool?
    }

    // MARK: - Static Variables

    static let workingShelfKey = "ohm.ask.workingShelfEnabled"
    private static let legacyRowLayoutKey = "ohm.ask.sidebarRowLayout.v1"

    // MARK: - Variables

    let searchCatalog: BrowserSearchCatalog
    #if os(iOS)
        let core: OhmKernel
        @AppStorage(BrowserTabLayout.storageKey) private var tabLayout = BrowserTabLayout.standard
        @State private var isDefaultBrowser = Self.checkMobileDefaultBrowser()
    #endif
    @State private var preferences = BrowserAppPreferenceStore.shared
    @State private var appearance = BrowserDeviceAppearanceStore.shared

    // MARK: - Actions - Migration

    /// Migrates the legacy `workingShelfEnabled` preference from the removed row-layout JSON once.
    @discardableResult
    static func migrateWorkingShelfPreference(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: workingShelfKey) != nil {
            return defaults.bool(forKey: workingShelfKey)
        }
        guard let data = defaults.data(forKey: legacyRowLayoutKey),
            let legacy = try? JSONDecoder().decode(LegacyRowLayoutPreference.self, from: data),
            let legacyValue = legacy.workingShelfEnabled
        else {
            return true
        }
        defaults.set(legacyValue, forKey: workingShelfKey)
        return legacyValue
    }

    #if os(iOS)
        @MainActor
        private static func checkMobileDefaultBrowser() -> Bool {
            if #available(iOS 18.2, *) {
                return (try? UIApplication.shared.isDefault(.webBrowser)) ?? false
            }
            return false
        }

        @MainActor
        private static func openMobileDefaultBrowserSettings() {
            let urlString: String
            if #available(iOS 18.2, *) {
                urlString = UIApplication.openDefaultApplicationsSettingsURLString
            } else {
                urlString = UIApplication.openSettingsURLString
            }
            if let url = URL(string: urlString) {
                UIApplication.shared.open(url)
            }
        }
    #endif

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                BrowserDefaultBrowserRow()
                OrbitSettingsForm {
                    OrbitSettingsPopUp(SettingsItem.startupBehavior.title, selection: $preferences.startupBehavior) {
                        ForEach([StartupBehavior.lastActiveTab, .showStartPage], id: \.self) { Text($0.title).tag($0) }
                    }
                    Toggle(isOn: $preferences.confirmsQuit) { Text(SettingsItem.confirmsQuit.title) }

                    OrbitSettingsPictures(
                        title: "Appearance", choices: BrowserAppearanceMode.all, selection: $appearance.mode
                    ) {
                        String(localized: $0.title)
                    } picture: { mode in
                        window(in: mode.colorScheme ?? .light)
                            .overlay {
                                // The system's is light by day and dark by night.
                                if mode.colorScheme == nil {
                                    window(in: .dark).mask(alignment: .trailing) { Rectangle().frame(width: 35) }
                                }
                            }
                    }
                    .orbitSettingsGroup()

                    OrbitSettingsRow(SettingsItem.appIcon.title) {
                        OhmIconPicker(selection: $appearance.iconBackground)
                    }
                    .orbitSettingsGroup()

                    OrbitSettingsPictures(
                        title: "Command bar opens with", choices: OrbitCommandBarMode.allCases,
                        selection: $appearance.defaultCommandBarMode
                    ) {
                        $0.title
                    } picture: {
                        commandBar($0)
                    }
                    .orbitSettingsGroup()
                }
            }
        #else
            Form {
                if !isDefaultBrowser {
                    Section {
                        Button {
                            Self.openMobileDefaultBrowserSettings()
                        } label: {
                            Label("Set as Default Browser", systemImage: "globe")
                        }
                    } footer: {
                        Text("Opens Settings so you can choose Ohm as your default browser app.")
                    }
                }

                Section("Appearance") {
                    Picker("Theme", selection: $appearance.mode) {
                        ForEach(BrowserAppearanceMode.all, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    OhmIconPicker(selection: $appearance.iconBackground)
                } header: {
                    Text(SettingsItem.appIcon.title)
                }

                Section("Tabs") {
                    // A phone has no room for either.
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        Picker("Tab layout", selection: $tabLayout) {
                            ForEach([BrowserTabLayout.standard, .compact]) { Text(verbatim: $0.title).tag($0) }
                        }
                    }
                    Picker(selection: $preferences.startupBehavior) {
                        ForEach(StartupBehavior.all, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        Text(SettingsItem.startupBehavior.title)
                    }
                    Toggle(isOn: focusesNewTabs) { Text("When a link opens a new tab, make it active") }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    isDefaultBrowser = Self.checkMobileDefaultBrowser()
                }

                Section("Search") {
                    engine("Search Engine", searchCatalog.defaultProvider, choose: searchCatalog.setDefault)
                    engine(
                        "Private window search engine", searchCatalog.privateDefaultProvider,
                        choose: searchCatalog.setPrivateDefault)
                    Toggle(
                        "Search Suggestions",
                        isOn: Binding(
                            get: { searchCatalog.suggestionsEnabled },
                            set: { searchCatalog.setSuggestionsEnabled($0) }
                        )
                    )
                }
            }
            .formStyle(.grouped)
        #endif
    }

    #if os(macOS)
        // MARK: - Actions - Drawing

        private func window(in scheme: ColorScheme) -> some View {
            VStack(alignment: .leading, spacing: 5) {
                OrbitSettingsPictureLights()
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary)
                Group {
                    OrbitSettingsPictureBar(isAccent: true, width: 24)
                    OrbitSettingsPictureBar(width: 58)
                    OrbitSettingsPictureBar(width: 44)
                }
                .padding(.leading, 6)
            }
            .frame(width: 70, height: 48, alignment: .top)
            .background(Color(nsColor: .textBackgroundColor))
            .environment(\.colorScheme, scheme)
        }

        /// An address and what it finds, or a question and its answer.
        private func commandBar(_ mode: OrbitCommandBarMode) -> some View {
            VStack(alignment: .leading, spacing: 5) {
                if mode == .search {
                    HStack(spacing: 3) {
                        Image(systemName: "magnifyingglass").font(.system(size: 7, weight: .bold))
                        OrbitSettingsPictureBar(isAccent: true, width: 26)
                    }
                    OrbitSettingsPictureBar()
                    OrbitSettingsPictureBar()
                    OrbitSettingsPictureBar(width: 40)
                } else {
                    OrbitSettingsPictureBar(isAccent: true, width: 30, height: 9)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    OrbitSettingsPictureBar(width: 46)
                    OrbitSettingsPictureBar(width: 34)
                    OrbitSettingsPictureBar(width: 40)
                }
            }
            .padding(7)
        }
    #else
        // MARK: - Actions - Rows

        private var focusesNewTabs: Binding<Bool> {
            Binding(
                get: { core.state.linkPreferences?.focusesNewTabs == true },
                set: { _ = try? core.send(SetLinkBehavior(behavior: .focusesNewTabs, isOn: $0)) })
        }

        @ViewBuilder
        private func engine(
            _ title: LocalizedStringKey, _ provider: SearchProvider?,
            choose: @escaping (SearchProvider) throws -> Void
        ) -> some View {
            let choices = searchCatalog.defaultChoices
            if !choices.isEmpty {
                Picker(
                    title,
                    selection: Binding(
                        get: { provider?.name ?? choices.first?.name ?? "" },
                        set: { name in
                            if let chosen = choices.first(where: { $0.name == name }) { try? choose(chosen) }
                        })
                ) {
                    ForEach(choices, id: \.name) { Text($0.title).tag($0.name) }
                }
            }
        }
    #endif
}

// MARK: - Spaces

struct OrbitSpacesSettingsPane: View {
    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting

    #if os(macOS)
        @State private var selectedSpaceID: UUID?
        @State private var renameError: String?
    #endif
    @State private var editedSpace: SpaceSheet.Subject?
    @State private var deletingSpace: SpaceModel?
    @State private var errorMessage: String?

    var body: some View {
        content
            .sheet(item: $editedSpace) { SpaceSheet($0, browser: browser, access: spaceAccess) }
            .confirmationDialog(
                "Delete “\(deletingSpace?.settings.name ?? "")”?",
                isPresented: .isPresent($deletingSpace),
                titleVisibility: .visible
            ) {
                if let space = deletingSpace {
                    Button("Delete Space", role: .destructive) {
                        deletingSpace = nil
                        Task {
                            do {
                                try await browser.deleteSpace(space.id, dataDeleter: dataDeleter)
                                errorMessage = nil
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                }
                Button("Cancel", role: .cancel) { deletingSpace = nil }
            } message: {
                if deletingSpace?.settings.requiresAuthentication == true {
                    Text("Everything in it is deleted, with its chats, passwords and passkeys.")
                } else {
                    Text(
                        "Its tabs, history and website data are deleted. Your chats, passwords and passkeys are kept.")
                }
            }
    }

    #if os(macOS)
        private var selectedSpace: SpaceModel? {
            browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
        }

        private var content: some View {
            OrbitSettingsListDetail {
                List(
                    selection: Binding(get: { selectedSpace?.id }, set: { selectedSpaceID = $0 ?? selectedSpaceID })
                ) {
                    ForEach(browser.spaceModels) { space in
                        HStack {
                            Label(space.settings.name, systemImage: space.settings.symbol)
                            Spacer()
                            if spaceAccess.isLocked(space) {
                                Image(systemName: "lock.fill").accessibilityLabel("Space Locked")
                            }
                        }
                        .frame(height: 32)
                        .listRowSeparator(.hidden)
                        .listItemTint(.monochrome)
                    }
                }
            } detail: {
                if let space = selectedSpace {
                    OrbitSettingsForm {
                        if spaceAccess.isLocked(space) {
                            OrbitSettingsLockedSpaceSection(
                                space: space, spaceAccess: spaceAccess,
                                description: "Unlock \(space.settings.name) to change its settings.")
                        } else {
                            OrbitSettingsRow("Name") {
                                OrbitSpaceNameField(name: space.settings.name) { rename(space, to: $0) }
                            }
                            OrbitSettingsCaption(failure: renameError)
                            Button("Edit Space…") { editedSpace = .edit(space.id) }
                            OrbitSpaceBrowsingRows(browser: browser, space: space)
                        }
                    }
                    .id(space.id)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
            } footer: {
                Button("New Space…", systemImage: "plus") { editedSpace = .new }
                    .orbitSettingsListButton()
                    .help("New Space")
                Button("Delete Space", systemImage: "minus") { deletingSpace = selectedSpace }
                    .orbitSettingsListButton()
                    .help("Delete Space")
                    .disabled(browser.spaceModels.count < 2)
                OrbitSettingsCaption(failure: errorMessage)
            }
        }
    #else
        private var content: some View {
            Form {
                Section {
                    ForEach(browser.spaceModels) { space in
                        let isLocked = spaceAccess.isLocked(space)
                        Group {
                            if browser.isPrivateBrowsing {
                                // A private Space keeps nothing, so there is nothing to set.
                                spaceRow(space, isLocked: isLocked)
                            } else {
                                NavigationLink {
                                    OrbitMobileSpaceSettings(browser: browser, space: space, spaceAccess: spaceAccess)
                                } label: {
                                    spaceRow(space, isLocked: isLocked)
                                }
                            }
                        }
                        .contextMenu {
                            spaceActionMenuItems(for: space)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if browser.spaceModels.count > 1 {
                                Button("Delete", systemImage: "trash") {
                                    deletingSpace = space
                                }
                                .tint(.red)
                            }
                            if !isLocked {
                                Button("Edit", systemImage: "pencil") { editedSpace = .edit(space.id) }
                                    .tint(.accentColor)
                            }
                        }
                    }

                    Button("New Space…", systemImage: "plus") { editedSpace = .new }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Spaces")
                } footer: {
                    Text("Each Space keeps its own cookies, tabs, and browsing profile.")
                }
            }
            .formStyle(.grouped)
        }

        private func spaceRow(_ space: SpaceModel, isLocked: Bool) -> some View {
            HStack(spacing: 10) {
                Image(systemName: space.settings.symbol)
                    .frame(width: 20)
                    .foregroundStyle(.secondary)
                Text(space.settings.name)
                    .fontWeight(.medium)
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if browser.selectedSpaceID == space.id {
                    Text("Active")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.secondary.opacity(0.16), in: Capsule())
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }

        @ViewBuilder
        private func spaceActionMenuItems(for space: SpaceModel) -> some View {
            let isLocked = spaceAccess.isLocked(space)
            Group {
                if !isLocked {
                    Button("Edit Space…", systemImage: "pencil") { editedSpace = .edit(space.id) }
                }
                if browser.spaceModels.count > 1 {
                    if !isLocked {
                        Divider()
                    }
                    Button("Delete Space", systemImage: "trash", role: .destructive) {
                        deletingSpace = space
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    #endif

    #if os(macOS)
        // MARK: - Actions - Spaces

        private func rename(_ space: SpaceModel, to name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let current = browser.spaceModel(space.id) ?? space
            if trimmed == current.settings.name {
                renameError = nil
                return
            }
            guard !spaceAccess.isLocked(current) else {
                renameError = String(localized: "Unlock this Space before renaming it.")
                return
            }
            if let rejection = browser.updateSpaceIdentity(
                current.id,
                name: trimmed,
                symbol: current.settings.symbol,
                accent: current.settings.accent
            ) {
                renameError = rejection.localizedDescription
            } else {
                renameError = nil
            }
        }
    #endif
}

extension SiteOrigin {
    init?(domainInput raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate),
            url.webScheme != nil,
            let origin = SiteOrigin(url: url),
            origin.host.contains(".") || origin.host == "localhost"
        else { return nil }
        self = origin
    }
}
