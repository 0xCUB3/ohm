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

    let browser: BrowserStore
    let searchCatalog: BrowserSearchCatalog
    @State private var appearance = BrowserDeviceAppearanceStore.shared
    #if !os(macOS)
        @AppStorage(Self.workingShelfKey) private var workingShelfEnabled = true
    #endif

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
            Form {
                Picker("Appearance", selection: $appearance.mode) {
                    ForEach(BrowserAppearanceMode.all, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260, alignment: .leading)

                if !searchCatalog.defaultChoices.isEmpty {
                    Picker(
                        "Search engine",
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
                    .frame(maxWidth: 260, alignment: .leading)
                }

                Toggle(
                    "Show search suggestions",
                    isOn: Binding(
                        get: { searchCatalog.suggestionsEnabled },
                        set: { searchCatalog.setSuggestionsEnabled($0) }
                    )
                )

                Picker("Command bar", selection: $appearance.defaultCommandBarMode) {
                    ForEach(OrbitCommandBarMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260, alignment: .leading)
            }
            .formStyle(.columns)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #else
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: $appearance.mode) {
                        ForEach(BrowserAppearanceMode.all, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle(isOn: $workingShelfEnabled) {
                        Text("Working section")
                        Text("Group background running threads into a collapsible Working section.")
                    }
                }

                Section("Search") {
                    if !searchCatalog.defaultChoices.isEmpty {
                        Picker(
                            "Search Engine",
                            selection: Binding(
                                get: {
                                    searchCatalog.defaultProvider?.name ?? searchCatalog.defaultChoices.first?.name
                                        ?? ""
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
            }
            .formStyle(.grouped)
        #endif
    }
}

// MARK: - Tabs (macOS)

#if os(macOS)
    struct OrbitTabsSettingsPane: View {
        // MARK: - Variables

        @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
        @AppStorage(OrbitGeneralSettingsPane.workingShelfKey) private var workingShelfEnabled = true

        var body: some View {
            Form {
                LabeledContent("Tab layout") {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(BrowserTabLayout.all) { option in
                            Button {
                                layout = option
                            } label: {
                                VStack(spacing: 6) {
                                    preview(option)
                                    Text(verbatim: option.title).font(.callout)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(layout == option ? .isSelected : [])
                        }
                    }
                    .padding(.bottom, 8)
                }
                Toggle("Group background threads in Working", isOn: $workingShelfEnabled)
            }
            .formStyle(.columns)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        private func preview(_ option: BrowserTabLayout) -> some View {
            let shape = RoundedRectangle(cornerRadius: 6)
            return HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 2) {
                        ForEach(0..<3) { _ in Circle().fill(.secondary).frame(width: 3, height: 3) }
                        if !option.showsSidebar {
                            Spacer(minLength: 0)
                            if option.inline { tab(false) }
                            tab(true).frame(width: 38)
                            if option.inline { tab(false) }
                            Spacer(minLength: 0)
                        }
                    }
                    if option.showsSidebar {
                        tab(true)
                        ForEach(0..<3) { _ in tab(false) }
                        Spacer(minLength: 0)
                    } else if !option.inline {
                        HStack(spacing: 2) {
                            tab(false)
                            tab(true)
                            tab(false)
                        }
                    }
                }
                .padding(4)
                .frame(width: option.showsSidebar ? 31 : nil)
                .background(.quaternary)
                .frame(maxHeight: .infinity, alignment: .top)
                if option.showsSidebar { Spacer(minLength: 0) }
            }
            .frame(width: 96, height: 62)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(shape)
            .overlay(shape.strokeBorder(.separator))
            .overlay {
                if layout == option {
                    shape.inset(by: -2).strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .accessibilityHidden(true)
        }

        private func tab(_ selected: Bool) -> some View {
            RoundedRectangle(cornerRadius: 2)
                .fill(selected ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(height: 6)
        }
    }

    struct OrbitEngineSettingsPane: View {
        // MARK: - Variables

        let browser: BrowserStore

        @State private var engineFailure: String?
        @State private var newRuleDomain = ""
        @State private var newRuleEngine: EngineKind?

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

        private var preferredNewRuleEngine: EngineKind {
            if let newRuleEngine, availableEngines.contains(newRuleEngine) {
                return newRuleEngine
            }
            return availableEngines.first { $0 != defaultEngine } ?? defaultEngine
        }

        // MARK: - Body

        var body: some View {
            OrbitMacSettingsScrollPane {
                OrbitMacSettingsSection("Browser Engine", showsDivider: availableEngines.count > 1) {
                    if availableEngines.count > 1 {
                        Picker(
                            "Default engine",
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
                        .frame(maxWidth: 240, alignment: .leading)
                    } else {
                        LabeledContent("Default engine") {
                            Text(defaultEngine.title)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if browser.core.state.enginePreferences.defaultEngine != nil {
                        Button("Use Recommended Engine") { selectDefaultEngine(nil) }
                    }

                    if let engineFailure {
                        Text(engineFailure)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text(
                        "Choose WebKit or Chromium as your default engine for new pages. Open pages keep their current engine."
                    )
                }

                if availableEngines.count > 1 {
                    OrbitMacSettingsSection("Site Rules", showsDivider: false) {
                        HStack(spacing: 8) {
                            TextField("example.com", text: $newRuleDomain)
                                .textFieldStyle(.roundedBorder)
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

                        if engineRules.isEmpty {
                            Text("No site rules")
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(engineRules.enumerated()), id: \.element.origin) { index, rule in
                                    HStack(spacing: 8) {
                                        Text(rule.origin.displayName)
                                        Spacer()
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
                                        Button("Remove", systemImage: "minus.circle") {
                                            forgetEngineRule(rule.origin)
                                        }
                                        .labelStyle(.iconOnly)
                                        .buttonStyle(.borderless)
                                    }
                                    .padding(.vertical, 6)
                                    if index < engineRules.count - 1 {
                                        Divider()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // MARK: - Actions - Rules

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
                try browser.core.send(
                    EditEngineRule(previousOrigin: rule.origin, origin: rule.origin, engine: engine))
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
    }
#endif

// MARK: - Ad Blocker

struct OrbitAdBlockerSettingsPane: View {
    // MARK: - Types

    private struct CustomFilterListCheckMessage: CustomFilterListCheckVisitor {
        func customFilterListReady(_ value: CustomFilterListReady) -> String? { nil }
        func customFilterListRejected(_ value: CustomFilterListRejected) -> String? { value.message }
    }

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
    @State private var newFilterListURL = ""
    @State private var customListError: String?
    @State private var newExceptionDomain = ""
    @State private var exceptionError: String?

    private var blockingSites: [SiteContentBlocking] {
        var seen = Set<SiteOrigin>()
        return core.state.blockingSites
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
            return CustomFilterListNote(text: SettingsLabel.filterListNotYetUpdated.text, isError: false)
        }
        return nil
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
                            Text(entry.list.url)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(entry.list.url)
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

                HStack(spacing: 8) {
                    TextField(
                        String(localized: SettingsLabel.filterListAddress.text),
                        text: $newFilterListURL,
                        prompt: Text(verbatim: "https://example.com/list.txt")
                    )
                    .labelsHidden()
                    .accessibilityLabel(SettingsLabel.filterListAddress.text)
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    #endif
                    .onSubmit(addCustomFilterList)
                    .onChange(of: newFilterListURL) { _, _ in
                        if customListError != nil { customListError = nil }
                    }

                    Button(String(localized: SettingsLabel.addFilterList.text), action: addCustomFilterList)
                        .disabled(newFilterListURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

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
                                _ = try? core.send(
                                    SetSiteContentBlocking(
                                        spaceID: site.spaceID, origin: site.origin, blocks: true)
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

    // MARK: - Actions - Custom Filter Lists

    private func addCustomFilterList() {
        let url = newFilterListURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        do {
            if let rejection = try core.query(CheckCustomFilterList(url: url)).visit(
                with: CustomFilterListCheckMessage()
            ) {
                customListError = rejection
                return
            }
            _ = try core.send(AddCustomFilterList(id: UUID(), url: url))
            newFilterListURL = ""
            customListError = nil
        } catch {
            if error.filterListAddressInvalid != nil {
                customListError = String(localized: SettingsLabel.enterHttpsAddress.text)
            } else if let limitReached = error.customFilterListLimitReached {
                customListError = String(
                    format: String(localized: SettingsLabel.customFilterListLimitReached.text),
                    Int64(limitReached.limit)
                )
            } else {
                customListError = error.explanation
            }
        }
    }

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
        let current = browser.spaceModel(space.id) ?? space
        if trimmed == current.settings.name {
            renameError = nil
            renamingSpace = nil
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
            renamingSpace = nil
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
