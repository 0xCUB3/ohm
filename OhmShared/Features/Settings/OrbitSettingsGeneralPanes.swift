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
                Section("Appearance") {
                    Picker("Theme", selection: $appearance.mode) {
                        ForEach(BrowserAppearanceMode.all, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Tabs") {
                    Picker(selection: $preferences.startupBehavior) {
                        ForEach(StartupBehavior.all, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        Text(SettingsItem.startupBehavior.title)
                    }
                    Toggle(isOn: focusesNewTabs) { Text("When a link opens a new tab, make it active") }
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

// MARK: - Ad Blocker

struct OrbitAdBlockerSettingsPane: View {
    // MARK: - Types

    private struct CustomFilterListNote {
        let text: LocalizedStringResource
        let isError: Bool
    }

    // MARK: - Variables

    let browser: BrowserStore
    let core: OhmKernel
    let spaceAccess: BrowserSpaceAccessController
    let filterListUpdater: BrowserFilterListUpdater?

    @State private var isUpdatingLists = false
    @State private var updateStatus: String?
    @State private var updateFailed = false
    @State private var customListError: String?
    @State private var newExceptionDomain = ""
    @State private var exceptionError: String?
    #if os(macOS)
        @State private var showsCustomLists = false
        @State private var showsPausedSites = false
    #endif

    private var pausedSites: [SiteContentBlocking] { Self.pausedSites(of: browser, access: spaceAccess) }

    private var blockingSites: [SiteContentBlocking] {
        var seen = Set<SiteOrigin>()
        return
            pausedSites
            .filter { seen.insert($0.origin).inserted }
            .sorted {
                $0.origin.displayName.localizedCaseInsensitiveCompare($1.origin.displayName) == .orderedAscending
            }
    }

    private func filterListSummary(for lists: FilterLists) -> String {
        let activeCount = lists.lists.filter(\.isOn).count + lists.customLists.filter(\.list.isOn).count
        let failingCount =
            lists.lists.filter { $0.isOn && $0.isFailing }.count
            + lists.customLists.filter { $0.list.isOn && $0.isFailing }.count
        let countLabel =
            activeCount == 1
            ? String(localized: "1 list active")
            : String(localized: "\(activeCount) lists active")
        if failingCount > 0 {
            let failureLabel =
                failingCount == 1
                ? String(localized: "1 failed")
                : String(localized: "\(failingCount) failed")
            return "\(countLabel) · \(failureLabel)"
        }
        return countLabel
    }

    private func customFilterListNote(for entry: CustomFilterListState) -> CustomFilterListNote? {
        guard entry.list.isOn else { return nil }
        if entry.isTooLarge {
            return CustomFilterListNote(text: SettingsLabel.filterListTooLarge.text, isError: true)
        }
        if entry.isFailing {
            return CustomFilterListNote(text: SettingsLabel.filterListUpdateFailed.text, isError: true)
        }
        if entry.updatedAt == nil {
            return CustomFilterListNote(text: "Not updated yet", isError: false)
        }
        return nil
    }

    private var level: Binding<ContentBlockingLevel> {
        Binding(
            get: { core.state.filterLists.level },
            set: { _ = try? core.send(SetContentBlockingLevel(level: $0)) })
    }

    private var lastUpdated: Date? {
        let lists = core.state.filterLists
        return (lists.lists.compactMap(\.updatedAt) + lists.customLists.compactMap(\.updatedAt)).max()
    }

    #if os(macOS)
        var body: some View {
            let lists = core.state.filterLists
            OrbitSettingsForm {
                OrbitSettingsPopUp("Protection level", selection: level) {
                    ForEach(ContentBlockingLevel.all, id: \.self) { Text($0.title).tag($0) }
                }
                OrbitSettingsCaption(Text(lists.level.summary))

                OrbitSettingsRow("Filter lists") {
                    HStack {
                        Button("Update Filter Lists") { Task { await updateFilterLists() } }
                            .disabled(isUpdatingLists)
                        if isUpdatingLists { ProgressView().controlSize(.small) }
                    }
                }
                .orbitSettingsGroup()
                OrbitSettingsCaption(Text(verbatim: listsCaption(for: lists)), isError: updateFailed)
                Button("Manage Custom Lists…") { showsCustomLists = true }
                    .disabled(!lists.level.blocksContent)

                OrbitSettingsRow("Paused sites") {
                    Button("Manage Paused Sites…") { showsPausedSites = true }
                }
                .orbitSettingsGroup()
            }
            .sheet(isPresented: $showsCustomLists) { customListsSheet(lists) }
            .sheet(isPresented: $showsPausedSites) { pausedSitesSheet }
        }

        /// How many lists are on and when they last updated, or what the last update ran into.
        private func listsCaption(for lists: FilterLists) -> String {
            if updateFailed, let updateStatus { return updateStatus }
            let summary = filterListSummary(for: lists)
            guard let lastUpdated else { return summary }
            return String(
                localized: "\(summary). Updated \(lastUpdated.formatted(date: .abbreviated, time: .shortened)).")
        }

        private func customListsSheet(_ lists: FilterLists) -> some View {
            OrbitSettingsSheet {
                OrbitFilterListAdder(core: core, error: $customListError)
                OrbitSettingsCaption(failure: customListError)
                List(lists.customLists, id: \.list.id) { entry in
                    HStack {
                        Toggle(
                            isOn: Binding(
                                get: { entry.list.isOn },
                                set: { setCustomFilterList(entry.list.id, isOn: $0) }
                            )
                        ) {
                            Text(verbatim: entry.title).lineLimit(1)
                            if let note = customFilterListNote(for: entry) {
                                Text(note.text).foregroundStyle(note.isError ? Color.red : Color.secondary)
                            }
                        }
                        .help(entry.list.url ?? "")
                        Spacer()
                        removeButton(
                            String(format: String(localized: SettingsLabel.removeFilterList.text), entry.title)
                        ) { removeCustomFilterList(entry.list.id) }
                    }
                }
                .orbitSettingsList(empty: lists.customLists.isEmpty ? "No Custom Lists" : nil)
            }
        }

        private var pausedSitesSheet: some View {
            OrbitSettingsSheet {
                addressField(
                    Text("Website"), prompt: "example.com", text: $newExceptionDomain, add: "Pause Blocking",
                    action: addException)
                OrbitSettingsCaption(failure: exceptionError)
                List(blockingSites, id: \.origin) { site in
                    HStack {
                        Text(verbatim: site.origin.displayName)
                        Spacer()
                        Button("Enable Blocking") { resumeBlocking(site) }.buttonStyle(.link)
                    }
                }
                .orbitSettingsList(empty: blockingSites.isEmpty ? "No Paused Sites" : nil)
            }
        }

        private func addressField(
            _ label: Text, prompt: String, text: Binding<String>, add: LocalizedStringResource,
            action: @escaping () -> Void
        ) -> some View {
            HStack {
                TextField(text: text, prompt: Text(verbatim: prompt)) { label }
                    .labelsHidden()
                    .autocorrectionDisabled()
                    .onSubmit(action)
                Button(action: action) { Text(add) }
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }

        private func removeButton(_ title: String, action: @escaping () -> Void) -> some View {
            Button(title, systemImage: "minus.circle", action: action)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(title)
        }
    #else
        var body: some View {
            let lists = core.state.filterLists
            Form {
                Section {
                    Picker("Protection Level", selection: level) {
                        ForEach(ContentBlockingLevel.all, id: \.self) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)

                    LabeledContent("Filter Lists", value: filterListSummary(for: lists))

                    if let lastUpdated {
                        LabeledContent(
                            "Last Updated",
                            value: lastUpdated.formatted(date: .abbreviated, time: .shortened)
                        )
                    }

                    HStack {
                        Button {
                            Task { await updateFilterLists() }
                        } label: {
                            if isUpdatingLists {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Updating Filter Lists…")
                                }
                            } else {
                                Text("Update Filter Lists")
                            }
                        }
                        .disabled(isUpdatingLists)

                        Spacer()

                        if let updateStatus {
                            Text(updateStatus)
                                .font(.caption)
                                .foregroundStyle(updateFailed ? Color.red : Color.secondary)
                        }
                    }
                } header: {
                    Text("Content Blocking")
                } footer: {
                    Text(lists.level.summary)
                }

                Section {
                    ForEach(lists.customLists, id: \.list.id) { entry in
                        let removeLabel = String(
                            format: String(localized: SettingsLabel.removeFilterList.text),
                            entry.title
                        )
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .lineLimit(1)
                                if let url = entry.list.url {
                                    Text(verbatim: url)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(url)
                                }
                                if let note = customFilterListNote(for: entry) {
                                    Text(note.text)
                                        .font(.caption)
                                        .foregroundStyle(note.isError ? Color.red : Color.secondary)
                                }
                            }
                            Spacer()
                            Toggle(
                                entry.title,
                                isOn: Binding(
                                    get: { entry.list.isOn },
                                    set: { setCustomFilterList(entry.list.id, isOn: $0) }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            Button {
                                removeCustomFilterList(entry.list.id)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(removeLabel)
                            .accessibilityLabel(removeLabel)
                        }
                    }

                    OrbitFilterListAdder(core: core, error: $customListError)

                    if let customListError {
                        Text(customListError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    if let title = SettingsSection.customFilterLists.title {
                        Text(title)
                    }
                } footer: {
                    Text(SettingsFootnote.customFilterListsSubscribe.text)
                }
                .disabled(!lists.level.blocksContent)

                Section("Paused Sites") {
                    HStack(spacing: 8) {
                        TextField("example.com", text: $newExceptionDomain)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .onSubmit(addException)
                        Button("Add Exception", action: addException)
                            .disabled(newExceptionDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let exceptionError {
                        Text(exceptionError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if blockingSites.isEmpty {
                        Text("No site exceptions")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(blockingSites, id: \.origin) { site in
                            HStack {
                                Text(site.origin.displayName)
                                Spacer()
                                Button("Enable Blocking", systemImage: "shield") {
                                    resumeBlocking(site)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    #endif

    // MARK: - Actions - Paused Sites

    /// Every site paused in a Space that isn't locked. A locked one keeps to
    /// itself which sites it has been to.
    static func pausedSites(
        of browser: BrowserStore, access: BrowserSpaceAccessController
    ) -> [SiteContentBlocking] {
        browser.core.state.blockingSites.filter { site in
            browser.spaceModel(site.spaceID).map { !access.isLocked($0) } ?? false
        }
    }

    // MARK: - Actions - Custom Filter Lists

    private func setCustomFilterList(_ id: UUID, isOn: Bool) {
        do {
            _ = try core.send(SetCustomFilterList(id: id, isOn: isOn))
            customListError = nil
        } catch {
            customListError = error.explanation
        }
    }

    private func removeCustomFilterList(_ id: UUID) {
        do {
            _ = try core.send(RemoveCustomFilterList(id: id))
            customListError = nil
        } catch {
            customListError = error.explanation
        }
    }

    // MARK: - Actions - Exceptions and Updates

    private func addException() {
        guard
            let space = browser.spaceModel(browser.selectedSpaceID) ?? browser.spaceModels.first
        else {
            exceptionError = String(localized: "No active Space available.")
            return
        }
        guard !spaceAccess.isLocked(space) else {
            exceptionError = String(localized: "Unlock \(space.settings.name) before adding site exceptions.")
            return
        }
        guard let origin = SiteOrigin(domainInput: newExceptionDomain) else {
            if !newExceptionDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                exceptionError = String(localized: "Enter a valid domain such as example.com.")
            }
            return
        }
        do {
            try core.send(SetSiteContentBlocking(spaceID: space.id, origin: origin, blocks: false))
            newExceptionDomain = ""
            exceptionError = nil
        } catch {
            exceptionError = error.localizedDescription
        }
    }

    private func resumeBlocking(_ site: SiteContentBlocking) {
        for paused in pausedSites where paused.origin == site.origin {
            _ = try? core.send(SetSiteContentBlocking(spaceID: paused.spaceID, origin: paused.origin, blocks: true))
        }
    }

    private func updateFilterLists() async {
        isUpdatingLists = true
        updateFailed = false
        defer { isUpdatingLists = false }
        do {
            try core.send(RefreshFilterLists())
        } catch {
            updateFailed = true
            updateStatus = error.localizedDescription
            return
        }
        guard let filterListUpdater else {
            updateFailed = true
            updateStatus = String(localized: "Filter list updater unavailable")
            return
        }
        await filterListUpdater.check()
        let updatedLists = core.state.filterLists
        let failingCount =
            updatedLists.lists.filter { $0.isOn && $0.isFailing }.count
            + updatedLists.customLists.filter { $0.list.isOn && $0.isFailing }.count
        if failingCount > 0 {
            updateFailed = true
            updateStatus =
                failingCount == 1
                ? String(localized: "1 list failed to update")
                : String(localized: "\(failingCount) lists failed to update")
        } else {
            updateFailed = false
            updateStatus = String(localized: "Up to date")
        }
    }
}

// MARK: - Spaces

struct OrbitSpacesSettingsPane: View {
    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting

    #if os(macOS)
        @State private var selectedSpaceID: UUID?
    #else
        @State private var renamingSpace: SpaceModel?
        @State private var draftName = ""
    #endif
    @State private var renameError: String?
    @State private var deletingSpace: SpaceModel?
    @State private var errorMessage: String?

    var body: some View {
        content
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
                Text("This removes the Space and clears its isolated browsing profile.")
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
                            OrbitSpaceBrowsingRows(browser: browser, space: space)
                        }
                    }
                    .id(space.id)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
            } footer: {
                Button("New Space", systemImage: "plus", action: addSpace)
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
                                Button("Rename", systemImage: "pencil") {
                                    beginRenaming(space)
                                }
                                .tint(.accentColor)
                            }
                        }
                    }

                    Button("New Space", systemImage: "plus", action: addSpace)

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
            .sheet(item: $renamingSpace) { space in
                NavigationStack {
                    Form {
                        TextField("Space Name", text: $draftName)
                            .onSubmit { rename(space, to: draftName) }
                        if let renameError {
                            Text(renameError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .formStyle(.grouped)
                    .navigationTitle("Rename Space")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") {
                                renameError = nil
                                renamingSpace = nil
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { rename(space, to: draftName) }
                                .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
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
                    Button("Rename", systemImage: "pencil") {
                        beginRenaming(space)
                    }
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

        private func beginRenaming(_ space: SpaceModel) {
            guard !spaceAccess.isLocked(space) else { return }
            renameError = nil
            draftName = space.settings.name
            renamingSpace = space
        }
    #endif

    // MARK: - Actions - Spaces

    private func addSpace() {
        do {
            try browser.addSpace()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func rename(_ space: SpaceModel, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let current = browser.spaceModel(space.id) ?? space
        if trimmed == current.settings.name {
            finishRenaming()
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
            finishRenaming()
        }
    }

    private func finishRenaming() {
        renameError = nil
        #if os(iOS)
            renamingSpace = nil
        #endif
    }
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
