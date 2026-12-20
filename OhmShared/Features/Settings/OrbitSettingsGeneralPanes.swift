import OhmCore
import SwiftUI

// MARK: - General & Appearance & Engine

#if os(macOS)
    private struct OrbitAppIconPicker: View {
        // MARK: - Variables

        private let dock = BrowserMacDockTile.shared
        @State private var selected =
            BrowserMacDockTile.shared.defaults.string(forKey: BrowserMacAppIconAssets.preferenceKey) ?? ""
        @State private var custom = BrowserMacCustomAppIcon.stored(in: BrowserMacDockTile.shared.defaults) ?? .standard

        var body: some View {
            HStack {
                OrbitSettingsPlatform.appIconPreview(named: selected, custom: custom, defaults: dock.defaults)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                Picker("App icon", selection: Binding(get: { selected }, set: select)) {
                    Text("Ohm").tag("")
                    ForEach(SpaceHouse.all, id: \.self) { house in
                        if let name = house.appIconName {
                            Text(house.title).tag(name)
                        }
                    }
                    Text("Custom").tag(BrowserMacCustomAppIcon.name)
                }
            }
            if selected == BrowserMacCustomAppIcon.name {
                HStack {
                    ForEach(Array([\BrowserMacCustomAppIcon.Face.top, \.middle, \.bottom].enumerated()), id: \.offset) {
                        index, key in
                        ColorPicker("Color \(index + 1)", selection: color(key), supportsOpacity: false)
                    }
                }
            }
        }

        // MARK: - Actions - Selection

        private func select(_ name: String) {
            if name == BrowserMacCustomAppIcon.name ? dock.wear(custom) : dock.select(name) {
                selected = name
            }
        }

        private func color(_ key: WritableKeyPath<BrowserMacCustomAppIcon.Face, BrowserMacCustomAppIcon.Swatch>)
            -> Binding<Color>
        {
            Binding {
                let swatch = custom.picked[keyPath: key]
                return Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue)
            } set: { value in
                guard let rgb = OrbitSettingsPlatform.srgbComponents(of: value) else { return }
                var face = custom.picked
                face[keyPath: key] = .init(red: rgb.red, green: rgb.green, blue: rgb.blue)
                let replacement = BrowserMacCustomAppIcon(colors: face)
                if dock.wear(replacement) { custom = replacement }
            }
        }
    }
#endif

struct OrbitGeneralSettingsPane: View {
    // MARK: - Types

    private struct LegacyRowLayoutPreference: Decodable {
        let workingShelfEnabled: Bool?
    }

    // MARK: - Static Variables

    private static let workingShelfKey = "ohm.ask.workingShelfEnabled"
    private static let legacyRowLayoutKey = "ohm.ask.sidebarRowLayout.v1"

    // MARK: - Variables

    let browser: BrowserStore
    let searchCatalog: BrowserSearchCatalog
    @State private var appearance = BrowserDeviceAppearanceStore.shared
    @AppStorage(Self.workingShelfKey) private var workingShelfEnabled = true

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
    #if os(macOS)
        @State private var engineFailure: String?
        @State private var newRuleDomain = ""
        @State private var newRuleEngine: EngineKind?
        @AppStorage("ohm.emptyPage.showsFavorites") private var showsFavoritesOnBlankPage = false

        private var defaultEngine: EngineKind {
            browser.core.state.engines?.engines.first(where: \.isDefault)?.kind
                ?? BrowserEngineRegistration.current.kind
        }

        private var availableEngines: [EngineKind] {
            browser.core.state.engines?.engines.map(\.kind) ?? [BrowserEngineRegistration.current.kind]
        }

        private var engineRules: [SiteEngineRule] {
            browser.core.state.enginePreferences.rules.sorted { $0.origin.displayName < $1.origin.displayName }
        }
    #endif

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearance.mode) {
                    ForEach(BrowserAppearanceMode.all, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                #if os(macOS)
                    OrbitAppIconPicker()
                    Toggle("Sidebar on right", isOn: $appearance.sidebarOnRight)
                    Toggle("Show favorites on blank page", isOn: $showsFavoritesOnBlankPage)
                #endif
                Toggle(isOn: $workingShelfEnabled) {
                    Text("Working section")
                    #if os(macOS)
                        Text("Group background running threads into a collapsible Working shelf at the bottom.")
                    #else
                        Text("Group background running threads into a collapsible Working section.")
                    #endif
                }
            }

            Section("Search") {
                #if os(macOS)
                    Picker("Default Command Bar Mode", selection: $appearance.defaultCommandBarMode) {
                        ForEach(OrbitCommandBarMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                #endif
                if !searchCatalog.defaultChoices.isEmpty {
                    Picker(
                        "Search Engine",
                        selection: Binding(
                            get: {
                                searchCatalog.defaultProvider?.name ?? searchCatalog.defaultChoices.first?.name ?? ""
                            },
                            set: { name in
                                if let provider = searchCatalog.defaultChoices.first(where: { $0.name == name }) {
                                    try? searchCatalog.setDefault(provider)
                                }
                            }
                        )
                    ) {
                        ForEach(searchCatalog.defaultChoices, id: \.name) { provider in
                            Text(provider.title).tag(provider.name)
                        }
                    }
                }
                Toggle(
                    "Search Suggestions",
                    isOn: Binding(
                        get: { searchCatalog.suggestionsEnabled },
                        set: { searchCatalog.setSuggestionsEnabled($0) }
                    )
                )
            }

            #if os(macOS)
                Section {
                    if availableEngines.count > 1 {
                        Picker(
                            "Default Engine",
                            selection: Binding(
                                get: { defaultEngine },
                                set: { selectDefaultEngine($0) }
                            )
                        ) {
                            ForEach(availableEngines, id: \.self) { engine in
                                Text(engine.title).tag(engine)
                            }
                        }
                        .pickerStyle(.segmented)
                    } else {
                        LabeledContent("Default Engine") {
                            Text(defaultEngine.title)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if browser.core.state.enginePreferences.defaultEngine != nil {
                        Button("Use Recommended Engine") { selectDefaultEngine(nil) }
                    }

                    if availableEngines.count > 1 {
                        HStack(spacing: 8) {
                            TextField("example.com", text: $newRuleDomain)
                                .onSubmit(addEngineRule)
                            Picker(
                                "Engine",
                                selection: Binding(
                                    get: { preferredNewRuleEngine },
                                    set: { newRuleEngine = $0 }
                                )
                            ) {
                                ForEach(availableEngines, id: \.self) { engine in
                                    Text(engine.title).tag(engine)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 116)
                            Button("Add Rule", action: addEngineRule)
                                .disabled(newRuleDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    if !engineRules.isEmpty {
                        ForEach(engineRules, id: \.origin) { rule in
                            HStack(spacing: 8) {
                                Text(rule.origin.displayName)
                                Spacer()
                                if availableEngines.count > 1 {
                                    Picker(
                                        "Engine",
                                        selection: Binding(
                                            get: { rule.engine },
                                            set: { updateEngineRule(rule, to: $0) }
                                        )
                                    ) {
                                        ForEach(availableEngines, id: \.self) { engine in
                                            Text(engine.title).tag(engine)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 116)
                                } else {
                                    Text(rule.engine.title)
                                        .foregroundStyle(.secondary)
                                }
                                Button("Remove", systemImage: "minus.circle") {
                                    forgetEngineRule(rule.origin)
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                            }
                        }
                    }

                    if let engineFailure {
                        Text(engineFailure)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Browser Engine")
                } footer: {
                    Text(
                        "Choose WebKit or Chromium as your default engine for new pages. Open pages keep their current engine."
                    )
                }
            #endif
        }
        .formStyle(.grouped)
    }

    #if os(macOS)
        private var preferredNewRuleEngine: EngineKind {
            if let newRuleEngine, availableEngines.contains(newRuleEngine) {
                return newRuleEngine
            }
            return availableEngines.first { $0 != defaultEngine } ?? defaultEngine
        }

        private func selectDefaultEngine(_ engine: EngineKind?) {
            do {
                try browser.core.send(SelectDefaultEngine(engine: engine))
                engineFailure = nil
            } catch {
                engineFailure = error.localizedDescription
            }
        }

        private func addEngineRule() {
            guard let origin = SiteOrigin(domainInput: newRuleDomain) else {
                if !newRuleDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    engineFailure = String(localized: "Enter a valid domain such as example.com.")
                }
                return
            }
            do {
                try browser.core.send(
                    EditEngineRule(previousOrigin: nil, origin: origin, engine: preferredNewRuleEngine))
                newRuleDomain = ""
                engineFailure = nil
            } catch {
                engineFailure = error.localizedDescription
            }
        }

        private func updateEngineRule(_ rule: SiteEngineRule, to engine: EngineKind) {
            guard rule.engine != engine else { return }
            do {
                try browser.core.send(EditEngineRule(previousOrigin: rule.origin, origin: rule.origin, engine: engine))
                engineFailure = nil
            } catch {
                engineFailure = error.localizedDescription
            }
        }

        private func forgetEngineRule(_ origin: SiteOrigin) {
            do {
                try browser.core.send(ForgetEngineRule(origin: origin))
                engineFailure = nil
            } catch {
                engineFailure = error.localizedDescription
            }
        }
    #endif
}

// MARK: - Ad Blocker

struct OrbitAdBlockerSettingsPane: View {
    // MARK: - Types

    private struct PausedSiteRow: Identifiable {
        let site: SiteContentBlocking
        let spaceName: String

        var id: String { "\(site.spaceID.uuidString)|\(site.origin.displayName)" }
    }

    // MARK: - Variables

    let browser: BrowserStore
    let core: OhmKernel
    let spaceAccess: BrowserSpaceAccessController
    let filterListUpdater: BrowserFilterListUpdater?

    @State private var isUpdatingLists = false
    @State private var updateStatus: String?
    @State private var updateFailed = false
    @State private var newExceptionDomain = ""
    @State private var exceptionError: String?

    private var pausedSiteRows: [PausedSiteRow] {
        var seen = Set<String>()
        return core.state.blockingSites
            .compactMap { site -> PausedSiteRow? in
                guard let space = browser.spaceModel(site.spaceID), !spaceAccess.isLocked(space) else {
                    return nil
                }
                let row = PausedSiteRow(site: site, spaceName: space.settings.name)
                guard seen.insert(row.id).inserted else { return nil }
                return row
            }
            .sorted { lhs, rhs in
                if lhs.site.origin.displayName != rhs.site.origin.displayName {
                    return lhs.site.origin.displayName.localizedStandardCompare(rhs.site.origin.displayName)
                        == .orderedAscending
                }
                return lhs.spaceName.localizedStandardCompare(rhs.spaceName) == .orderedAscending
            }
    }

    private func filterListSummary(for lists: FilterLists) -> String {
        let activeCount = lists.lists.filter(\.isOn).count + lists.customLists.count
        let failingCount =
            lists.lists.filter { $0.isOn && $0.isFailing }.count
            + lists.customLists.filter(\.isFailing).count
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

    var body: some View {
        let lists = core.state.filterLists
        let lastUpdated = (lists.lists.compactMap(\.updatedAt) + lists.customLists.compactMap(\.updatedAt)).max()
        Form {
            Section {
                Picker(
                    "Protection Level",
                    selection: Binding(
                        get: { lists.level },
                        set: { _ = try? core.send(SetContentBlockingLevel(level: $0)) }
                    )
                ) {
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

            Section("Paused Sites") {
                HStack(spacing: 8) {
                    TextField("example.com", text: $newExceptionDomain)
                        .onSubmit(addException)
                    Button("Add Exception", action: addException)
                        .disabled(newExceptionDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let exceptionError {
                    Text(exceptionError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if pausedSiteRows.isEmpty {
                    Text("No site exceptions")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pausedSiteRows) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.site.origin.displayName)
                                if browser.spaceModels.count > 1 {
                                    Text(row.spaceName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Enable Blocking", systemImage: "shield") {
                                _ = try? core.send(
                                    SetSiteContentBlocking(
                                        spaceID: row.site.spaceID, origin: row.site.origin, blocks: true)
                                )
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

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
            + updatedLists.customLists.filter(\.isFailing).count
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

    @State private var renamingSpace: SpaceModel?
    @State private var draftName = ""
    @State private var renameError: String?
    @State private var deletingSpace: SpaceModel?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                ForEach(browser.spaceModels) { space in
                    let isLocked = spaceAccess.isLocked(space)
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
                        #if os(macOS)
                            if !isLocked || browser.spaceModels.count > 1 {
                                Menu {
                                    spaceActionMenuItems(for: space)
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .foregroundStyle(.secondary)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help("Space Actions")
                                .accessibilityLabel("Space Actions")
                            }
                        #endif
                    }
                    .contentShape(Rectangle())
                    .contextMenu {
                        spaceActionMenuItems(for: space)
                    }
                    #if os(iOS)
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
                    #endif
                }

                Button("New Space", systemImage: "plus") {
                    do {
                        try browser.addSpace()
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }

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
                        .onSubmit { saveRenamedSpace(space) }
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
                        Button("Save") { saveRenamedSpace(space) }
                            .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            #if os(macOS)
                .frame(minWidth: 320, minHeight: 160)
            #endif
        }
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

    private func saveRenamedSpace(_ space: SpaceModel) {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == space.settings.name {
            renameError = nil
            renamingSpace = nil
            return
        }
        guard !spaceAccess.isLocked(space) else {
            renameError = String(localized: "Unlock this Space before renaming it.")
            return
        }
        let updated = browser.updateSpaceIdentity(
            space.id,
            name: trimmed,
            symbol: space.settings.symbol,
            accent: space.settings.accent
        )
        if updated {
            renameError = nil
            renamingSpace = nil
        } else {
            renameError = String(localized: "Couldn’t rename this Space.")
        }
    }
}

extension SiteOrigin {
    fileprivate init?(domainInput raw: String) {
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
