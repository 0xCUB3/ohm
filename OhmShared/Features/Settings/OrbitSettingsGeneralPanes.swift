import OhmCore
import SwiftUI

// MARK: - General

struct OrbitGeneralSettingsPane: View {
    // MARK: - Types

    private struct LegacyRowLayoutPreference: Decodable { let workingShelfEnabled: Bool? }

    // MARK: - Static Variables

    static let workingShelfKey = "ohm.ask.workingShelfEnabled"
    private static let legacyRowLayoutKey = "ohm.ask.sidebarRowLayout.v1"

    // MARK: - Variables

    let searchCatalog: BrowserSearchCatalog
    #if os(macOS)
        @Environment(BrowserSoftwareUpdateService.self) private var softwareUpdates: BrowserSoftwareUpdateService?
    #else
        let browser: BrowserStore
        @State private var showsSafariImport = false
        @State private var safariImportSummary: String?
        @AppStorage(BrowserTabLayout.storageKey) private var tabLayout = BrowserTabLayout.standard
        @AppStorage(OhmMobileAccentColor.storageKey) private var accentColor = OhmMobileAccentColor.ohm
        @State private var isDefaultBrowser = Self.checkMobileDefaultBrowser()
    #endif
    @Bindable private var zoom = BrowserDefaultPageZoomStore.shared
    @State private var preferences = BrowserAppPreferenceStore.shared
    @State private var appearance = BrowserDeviceAppearanceStore.shared
    private var zoomOptions: some View {
        let levels = Set(DescribePageZoomStep.levels + [Double(zoom.defaultZoom)])
        return ForEach(levels.sorted(), id: \.self) { level in
            Text(level, format: .percent).tag(CGFloat(level))
        }
    }

    private var aiFeatures: OhmAIFeatures { OhmAIFeatures.shared }
    private var aiFeaturesBinding: Binding<Bool> {
        Binding(get: { aiFeatures.isEnabled }, set: { aiFeatures.setEnabled($0) })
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
                    OrbitSettingsPopUp("Default page zoom", selection: $zoom.defaultZoom) { zoomOptions }
                        .orbitSettingsGroup()
                    OrbitSettingsPictures(
                        title: "Appearance", choices: BrowserAppearanceMode.all, selection: $appearance.mode
                    ) {
                        String(localized: $0.title)
                    } picture: { mode in
                        window(in: mode.colorScheme ?? .light).overlay {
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
                    if aiFeatures.isEnabled {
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
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("AI features", isOn: aiFeaturesBinding)
                        OrbitSettingsCaption(Text("Agents and memory"), underCheckbox: true)
                    }
                    .orbitSettingsGroup()
                    if let softwareUpdates { OrbitSoftwareUpdateRows(updates: softwareUpdates) }
                }
            }
        #else
            Form {
                if !isDefaultBrowser {
                    Section {
                        Button(action: Self.openMobileDefaultBrowserSettings) {
                            Label("Set as Default Browser", systemImage: "globe")
                        }
                    } footer: {
                        Text("Opens Settings so you can choose Ohm as your default browser app.")
                    }
                }
                Section {
                    Button {
                        showsSafariImport = true
                    } label: {
                        Label("Import from Safari…", systemImage: "safari")
                    }
                    .sheet(isPresented: $showsSafariImport) {
                        SafariImportSheet(browser: browser) { safariImportSummary = $0 }
                    }
                } footer: {
                    if let safariImportSummary { Text(verbatim: safariImportSummary) }
                }
                Section("Appearance") {
                    Picker("Theme", selection: $appearance.mode) {
                        ForEach(BrowserAppearanceMode.all, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    // A menu keeps the tint it was made with, so each here is made again for a new accent.
                    Picker("Default Page Zoom", selection: $zoom.defaultZoom) { zoomOptions }.id(accentColor)
                }
                Section {
                    OhmIconPicker(selection: $appearance.iconBackground)
                } header: {
                    Text(SettingsItem.appIcon.title)
                }
                Section {
                    OhmAccentColorPicker(selection: $accentColor)
                } header: {
                    Text("Accent Color")
                }
                Section("Tabs") {
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        Picker("Tab Layout", selection: $tabLayout) {
                            ForEach([BrowserTabLayout.standard, .compact]) { Text(verbatim: $0.title).tag($0) }
                        }
                        .id(accentColor)
                    }
                    Picker(selection: $preferences.startupBehavior) {
                        ForEach(StartupBehavior.all, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        Text(SettingsItem.startupBehavior.title)
                    }
                    .id(accentColor)
                    Toggle(isOn: focusesNewTabs) { Text("When a link opens a new tab, make it active") }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    isDefaultBrowser = Self.checkMobileDefaultBrowser()
                }
                Section("Search") {
                    engine("Search Engine", searchCatalog.defaultProvider, choose: searchCatalog.setDefault)
                        .id(accentColor)
                    engine(
                        "Private Search Engine", searchCatalog.privateDefaultProvider,
                        choose: searchCatalog.setPrivateDefault
                    )
                    .id(accentColor)
                    Toggle(
                        "Search Suggestions",
                        isOn: Binding(
                            get: { searchCatalog.suggestionsEnabled },
                            set: { searchCatalog.setSuggestionsEnabled($0) }))
                    Toggle("Prefer visited sites over search", isOn: $preferences.palette.prefersSitesOverSearch)
                    Toggle("Autocomplete visited addresses", isOn: $preferences.palette.completesInline)
                }
                Section {
                    Toggle(isOn: aiFeaturesBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("AI Features")
                            Text("Agents and memory").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        #endif
    }

    // MARK: - Actions - Migration

    /// Migrates the legacy `workingShelfEnabled` preference from the removed row-layout JSON once.
    @discardableResult
    static func migrateWorkingShelfPreference(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: workingShelfKey) != nil { return defaults.bool(forKey: workingShelfKey) }
        guard let data = defaults.data(forKey: legacyRowLayoutKey),
            let legacyValue = (try? JSONDecoder().decode(LegacyRowLayoutPreference.self, from: data))?
                .workingShelfEnabled
        else { return true }
        defaults.set(legacyValue, forKey: workingShelfKey)
        return legacyValue
    }

    #if os(macOS)
        // MARK: - Actions - Drawing

        private func window(in scheme: ColorScheme) -> some View {
            VStack(alignment: .leading, spacing: 5) {
                OrbitSettingsPictureLights()
                    .padding(4).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary)
                Group {
                    OrbitSettingsPictureBar(isAccent: true, width: 24)
                    OrbitSettingsPictureBar(width: 58)
                    OrbitSettingsPictureBar(width: 44)
                }
                .padding(.leading, 6)
            }
            .frame(width: 70, height: 48, alignment: .top).background(Color(nsColor: .textBackgroundColor))
            .environment(\.colorScheme, scheme)
        }

        private func commandBar(_ mode: OrbitCommandBarMode) -> some View {
            VStack(alignment: .leading, spacing: 5) {
                if mode == .search {
                    HStack(spacing: 3) {
                        Image(systemName: "magnifyingglass").font(.system(size: 7, weight: .bold))
                        OrbitSettingsPictureBar(isAccent: true, width: 26)
                    }
                    OrbitSettingsPictureBar()
                } else {
                    OrbitSettingsPictureBar(isAccent: true, width: 30, height: 9)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    OrbitSettingsPictureBar(width: 46)
                }
                OrbitSettingsPictureBar(width: mode == .search ? nil : 34)
                OrbitSettingsPictureBar(width: 40)
            }
            .padding(7)
        }
    #else
        // MARK: - Actions - Default Browser & Rows

        @MainActor
        private static func checkMobileDefaultBrowser() -> Bool {
            (try? UIApplication.shared.isDefault(.webBrowser)) ?? false
        }

        @MainActor
        private static func openMobileDefaultBrowserSettings() {
            if let url = URL(string: UIApplication.openDefaultApplicationsSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }

        private var focusesNewTabs: Binding<Bool> {
            Binding(
                get: { browser.core.state.linkPreferences?.focusesNewTabs == true },
                set: { _ = try? browser.core.send(SetLinkBehavior(behavior: .focusesNewTabs, isOn: $0)) })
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
                        set: { name in if let chosen = choices.first(where: { $0.name == name }) { try? choose(chosen) }
                        })
                ) { ForEach(choices, id: \.name) { Text($0.title).tag($0.name) } }
            }
        }
    #endif
}

// MARK: - Software Updates

#if os(macOS)
    /// Which Ohm runs, where its next update stands, and how it looks for one.
    private struct OrbitSoftwareUpdateRows: View {
        // MARK: - Variables

        @Bindable var updates: BrowserSoftwareUpdateService
        private let about = BrowserAboutBuildInformation.current

        // MARK: - Body

        var body: some View {
            OrbitSettingsRow("Software Update") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Version \(about.version) (\(about.build))")
                        if let commit = about.commit {
                            Text(verbatim: String(commit.prefix(7))).monospaced().foregroundStyle(.secondary)
                        }
                    }
                    .textSelection(.enabled)
                    if updates.isEnabled {
                        status
                    } else {
                        OrbitSettingsCaption(failure: updates.startErrorDescription)
                            ?? OrbitSettingsCaption(Text("This copy of Ohm doesn’t update itself."))
                    }
                }
                .frame(width: OrbitSettingsMetrics.captionWidth, alignment: .leading)
            }
            .orbitSettingsGroup()
            if updates.isEnabled {
                if updates.offeredChannels.count > 1 {
                    OrbitSettingsPopUp("Update channel", selection: $updates.channel) {
                        ForEach(updates.offeredChannels) { Text($0.title).tag($0) }
                    }
                    OrbitSettingsCaption(Text(updates.channel.guidance))
                }
                Toggle("Check for updates automatically", isOn: $updates.automaticallyChecksForUpdates)
                Toggle("Download updates automatically", isOn: $updates.automaticallyDownloadsUpdates)
                    .disabled(!updates.automaticallyChecksForUpdates)
            }
        }

        @ViewBuilder
        private var status: some View {
            switch updates.status {
            case .idle:
                Button("Check for Updates…", action: updates.checkForUpdates)
            case .checking:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking for Updates").foregroundStyle(.secondary)
                }
            case .upToDate(let checkedAt):
                OrbitSettingsCaption(
                    Text("Up to date. Last checked \(checkedAt.formatted(date: .abbreviated, time: .shortened))."))
                Button("Check for Updates…", action: updates.checkForUpdates)
            case .available(let version, let notes):
                VStack(alignment: .leading, spacing: 2) {
                    Text("Update Available")
                    OrbitSettingsCaption(Text("Version \(version)"))
                    if let notes { OrbitSettingsCaption(Text(verbatim: notes)).lineLimit(3) }
                }
                Button("Install Update", action: updates.installAvailableUpdate).buttonStyle(.borderedProminent)
            case .downloading(let version, let fraction):
                ProgressView(value: fraction) { Text("Downloading Ohm \(version)") }
                    .progressViewStyle(.linear)
            case .readyToInstall(let version):
                Text("Ohm \(version) is ready to install.")
                Button("Restart to Update", action: updates.restartToInstall).buttonStyle(.borderedProminent)
            case .failed(let message):
                OrbitSettingsCaption(failure: message)
                Button("Try Again", action: updates.checkForUpdates)
            }
        }
    }
#endif

// MARK: - Spaces

struct OrbitSpacesSettingsPane: View {
    // MARK: - Types

    /// A deletion the person has been asked to confirm.
    private struct Deletion {
        let space: SpaceModel
        let includesSubSpaces: Bool
    }

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting
    #if os(macOS)
        @State private var selectedSpaceID: UUID?
        @State private var renameError: String?
    #else
        @Environment(\.ohmAccent) private var ohmAccent
    #endif
    @State private var editedSpace: SpaceSheet.Subject?
    @State private var deletion: Deletion?
    @State private var errorMessage: String?

    // MARK: - Body

    var body: some View {
        content
            .sheet(item: $editedSpace) { SpaceSheet($0, browser: browser, access: spaceAccess) }
            .confirmationDialog(
                deletion.map(title(of:)) ?? "", isPresented: .isPresent($deletion), titleVisibility: .visible,
                presenting: deletion
            ) { asked in
                if handsGroupOver(asked) {
                    ForEach(subSpaces(of: asked.space)) { heir in
                        Button("Keep in \(heir.settings.name)", role: .destructive) {
                            delete(asked.space, newPrimaryID: heir.id)
                        }
                    }
                } else {
                    Button(confirmation(of: asked), role: .destructive) {
                        if asked.includesSubSpaces { deleteGroup(asked.space) } else { delete(asked.space) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: message(of: $0))
            }
    }

    #if os(macOS)
        private var selectedSpace: SpaceModel? {
            let spaces = browser.availableSpaces
            return spaces.first { $0.id == selectedSpaceID ?? browser.selectedSpaceID } ?? spaces.first
        }

        private var content: some View {
            OrbitSettingsListDetail {
                List(selection: Binding(get: { selectedSpace?.id }, set: { selectedSpaceID = $0 ?? selectedSpaceID })) {
                    ForEach(browser.availableSpaces) { space in
                        HStack {
                            Label {
                                Text(verbatim: space.settings.name)
                            } icon: {
                                SpaceAccentIcon(space: space)
                            }
                            Spacer()
                            if spaceAccess.isLocked(space) {
                                Image(systemName: "lock.fill").accessibilityLabel("Space Locked")
                            }
                        }
                        .frame(height: 32).listRowSeparator(.hidden)
                        .contextMenu { spaceActionMenuItems(for: space) }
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
                            HStack {
                                Button("Edit Space…") { editedSpace = .edit(space.id) }
                                if spaceAccess.canLock(space) {
                                    Button("Lock Space", systemImage: "lock.fill") { spaceAccess.lock(space.id) }
                                }
                            }
                            OrbitSpaceBrowsingRows(browser: browser, space: space)
                        }
                    }
                    .id(space.id).frame(maxHeight: .infinity, alignment: .top)
                }
            } footer: {
                Button("New Space…", systemImage: "plus") { editedSpace = .new }
                    .orbitSettingsListButton().help("New Space")
                if let space = selectedSpace {
                    if subSpaces(of: space).isEmpty {
                        Button("Delete Space", systemImage: "minus") { askToDelete(space) }
                            .orbitSettingsListButton().help("Delete Space").disabled(!canDelete(space))
                    } else {
                        Menu {
                            deletionMenuItems(for: space).labelStyle(.titleAndIcon)
                        } label: {
                            Label("Delete Space", systemImage: "minus").orbitSettingsListButton()
                        }
                        .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("Delete Space")
                    }
                }
                OrbitSettingsCaption(failure: errorMessage)
            }
        }
    #else
        private var content: some View {
            Form {
                Section {
                    ForEach(browser.availableSpaces) { space in
                        let isLocked = spaceAccess.isLocked(space)
                        Group {
                            if browser.isPrivateBrowsing {
                                spaceRow(space, isLocked: isLocked)
                            } else {
                                NavigationLink {
                                    OrbitMobileSpaceSettings(browser: browser, space: space, spaceAccess: spaceAccess)
                                } label: {
                                    spaceRow(space, isLocked: isLocked)
                                }
                            }
                        }
                        .contextMenu { spaceActionMenuItems(for: space) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if canDelete(space) {
                                Button("Delete", systemImage: "trash") { askToDelete(space) }
                                    .tint(OhmStatusTone.danger.color)
                            }
                            if !isLocked {
                                Button("Edit", systemImage: "pencil") { editedSpace = .edit(space.id) }
                                    .tint(ohmAccent)
                            }
                        }
                    }
                    Button("New Space…", systemImage: "plus") { editedSpace = .new }
                    if let errorMessage {
                        Text(verbatim: errorMessage).font(.caption).foregroundStyle(OhmStatusTone.danger.color)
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
                SpaceAccentIcon(space: space, size: 26)
                Text(space.settings.name).fontWeight(.medium)
                if isLocked {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("Space Locked")
                }
                if browser.selectedSpaceID == space.id {
                    Text("Active").font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.secondary.opacity(0.16), in: Capsule())
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
    #endif

    // MARK: - Actions - Menus

    @ViewBuilder
    private func spaceActionMenuItems(for space: SpaceModel) -> some View {
        Group {
            if !spaceAccess.isLocked(space) {
                Button("Edit Space…", systemImage: "pencil") { editedSpace = .edit(space.id) }
            }
            if spaceAccess.canLock(space) {
                Button("Lock Space", systemImage: "lock.fill") { spaceAccess.lock(space.id) }
            }
            Divider()
            deletionMenuItems(for: space)
        }
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private func deletionMenuItems(for space: SpaceModel) -> some View {
        Button("Delete Space…", systemImage: "trash", role: .destructive) { askToDelete(space) }
            .disabled(!canDelete(space))
        if !subSpaces(of: space).isEmpty {
            Button(
                "Delete “\(space.settings.name)” and Its Sub-Spaces…", systemImage: "trash", role: .destructive
            ) {
                askToDelete(space, includingSubSpaces: true)
            }
            .disabled(!canDelete(space, includingSubSpaces: true))
        }
    }

    // MARK: - Actions - Deleting

    /// The Sub-Spaces that `space` leads and that stay.
    private func subSpaces(of space: SpaceModel) -> [SpaceModel] {
        browser.availableSpaces.filter { $0 !== space && browser.primary(of: $0) === space }
    }

    /// Whether a Space would be left once `space` is gone.
    private func canDelete(_ space: SpaceModel, includingSubSpaces: Bool = false) -> Bool {
        browser.availableSpaces.count > 1 + (includingSubSpaces ? subSpaces(of: space).count : 0)
    }

    /// Whether `deletion` leaves Sub-Spaces, one of which takes over what they share.
    private func handsGroupOver(_ deletion: Deletion) -> Bool {
        !deletion.includesSubSpaces && !subSpaces(of: deletion.space).isEmpty
    }

    /// Asks before deleting. A locked Space that leads Sub-Spaces is unlocked first, since what its group shares
    /// passes on or goes with it.
    private func askToDelete(_ space: SpaceModel, includingSubSpaces: Bool = false) {
        errorMessage = nil
        let asked = Deletion(space: space, includesSubSpaces: includingSubSpaces)
        guard !subSpaces(of: space).isEmpty, spaceAccess.isLocked(space) else {
            deletion = asked
            return
        }
        Task {
            do {
                if try await spaceAccess.unlockUnlessCanceled(space) { deletion = asked }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func title(of deletion: Deletion) -> String {
        let name = deletion.space.settings.name
        let title =
            if deletion.includesSubSpaces {
                try? SpaceQuestionLabel.deleteGroupTitle.localizedText(
                    argument: name, count: subSpaces(of: deletion.space).count)
            } else {
                try? SpaceQuestionLabel.deleteSpaceTitle.localizedText(argument: name)
            }
        return title ?? name
    }

    private func confirmation(of deletion: Deletion) -> String {
        let label: SpaceQuestionLabel =
            deletion.includesSubSpaces
            ? .deleteGroupConfirm
            : browser.primary(of: deletion.space) === deletion.space ? .deleteStandaloneConfirm : .deleteSubSpaceConfirm
        return (try? label.localizedPlainText()) ?? String(localized: "Delete Space")
    }

    /// What goes, in the core's words, then what becomes of the chats, passwords and passkeys, which it leaves out.
    private func message(of deletion: Deletion) -> String {
        let space = deletion.space
        let primary = browser.primary(of: space)
        let handsOver = handsGroupOver(deletion)
        let goes =
            if deletion.includesSubSpaces {
                try? SpaceQuestionLabel.deleteGroupMessage.localizedPlainText()
            } else if handsOver {
                try? SpaceQuestionLabel.deletePrimaryMessage.localizedText(argument: space.settings.name)
            } else if primary !== space {
                try? SpaceQuestionLabel.deleteSubSpaceMessage.localizedText(argument: primary.settings.name)
            } else {
                try? SpaceQuestionLabel.deleteStandaloneMessage.localizedPlainText()
            }
        // A protected Space takes its chats along, unless a Sub-Space takes over; see `BrowserStore.deleteSpace`.
        let kept =
            space.settings.requiresAuthentication && !handsOver
            ? String(localized: "Chats are deleted too. Passwords and passkeys are kept.")
            : String(localized: "Chats, passwords and passkeys are kept.")
        return [goes, kept].compactMap(\.self).joined(separator: "\n\n")
    }

    private func delete(_ space: SpaceModel, newPrimaryID: UUID? = nil) {
        Task {
            do {
                try await browser.deleteSpace(space.id, newPrimaryID: newPrimaryID, dataDeleter: dataDeleter)
                errorMessage = nil
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func deleteGroup(_ space: SpaceModel) {
        // The core deletes a locked group too, so a lock that closed while the person was asked is minded here.
        guard !spaceAccess.isLocked(space) else {
            errorMessage = String(localized: "Unlock this Space before deleting it.")
            return
        }
        let leaving = Set(subSpaces(of: space).map(\.id) + [space.id])
        Task {
            do {
                try browser.family.commit(
                    BeginDeletingSpaceGroup(
                        workspaceID: browser.family.workspaceID, windowID: browser.windowID, spaceID: space.id),
                    from: browser)
                await browser.resumePendingSpaceDeletions(dataDeleter: dataDeleter)
                let remains = browser.spaceModels.contains { leaving.contains($0.id) }
                errorMessage = remains ? browser.localSyncErrorDescription : nil
            } catch { errorMessage = error.localizedDescription }
        }
    }

    #if os(macOS)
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
            renameError =
                browser.updateSpaceIdentity(
                    current.id, name: trimmed, symbol: current.settings.symbol, accent: current.settings.accent
                )?.localizedDescription
        }
    #endif
}

extension SiteOrigin {
    init?(domainInput raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let url = URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"), url.webScheme != nil,
            let origin = SiteOrigin(url: url), origin.host.contains(".") || origin.host == "localhost"
        else { return nil }
        self = origin
    }
}
