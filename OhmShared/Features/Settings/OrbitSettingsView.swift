import SwiftUI

extension EnvironmentValues {
    @Entry var filterListUpdater: BrowserFilterListUpdater?
}
#if os(macOS)
    import AppKit
    import OhmAgentRuntime
#elseif os(iOS)
    import UIKit
#endif

/// The unified Orbit Settings experience shared by macOS (dedicated native
/// `NSWindow`) and iOS/iPadOS (native `NavigationStack` sheet).
struct OrbitSettingsView: View {
    enum SectionID: String, CaseIterable, Identifiable, Hashable {
        case general
        case adBlocker
        case spaces
        #if os(macOS)
            case extensions
        #endif
        case aiAndMemory
        case devices
        case passwords
        case privacy

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: String(localized: "General")
            case .adBlocker: String(localized: "Ad Blocker")
            case .spaces: String(localized: "Spaces")
            #if os(macOS)
                case .extensions: String(localized: "Extensions")
            #endif
            case .aiAndMemory: String(localized: "AI & Memory")
            case .devices: String(localized: "Devices")
            case .passwords: String(localized: "Passwords & Vault")
            case .privacy: String(localized: "Privacy")
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .adBlocker: "shield.lefthalf.filled"
            case .spaces: "square.grid.2x2"
            #if os(macOS)
                case .extensions: "puzzlepiece.extension"
            #endif
            case .aiAndMemory: "circle.inset.filled"
            case .devices: "laptopcomputer.and.iphone"
            case .passwords: "key.fill"
            case .privacy: "hand.raised"
            }
        }

        static func from(_ destination: BrowserSettingsDestination?) -> SectionID {
            guard let destination else { return .general }
            switch destination.name {
            case "adBlocking", "contentBlocking": return .adBlocker
            case "spaces": return .spaces
            case "extensions":
                #if os(macOS)
                    return .extensions
                #else
                    return .general
                #endif
            case "ask", "memory", "agents": return .aiAndMemory
            case "devices", "deviceLink": return .devices
            case "passwords": return .passwords
            case "privacy": return .privacy
            default: return .general
            }
        }
    }

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting
    var initialSection: SectionID = .general
    var onDismiss: (() -> Void)? = nil

    @State private var selection: SectionID
    #if !os(macOS)
        @State private var splitSelection: SectionID?
        @State private var compactPath: [SectionID]
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var searchCatalog: BrowserSearchCatalog

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.filterListUpdater) private var filterListUpdater

    init(
        browser: BrowserStore,
        spaceAccess: BrowserSpaceAccessController,
        dataDeleter: any BrowserSpaceDataDeleting,
        initialSection: SectionID = .general,
        onDismiss: (() -> Void)? = nil
    ) {
        self.browser = browser
        self.spaceAccess = spaceAccess
        self.dataDeleter = dataDeleter
        self.initialSection = initialSection
        self.onDismiss = onDismiss
        _selection = State(initialValue: initialSection)
        #if !os(macOS)
            _splitSelection = State(initialValue: initialSection)
            _compactPath = State(initialValue: initialSection == .general ? [] : [initialSection])
        #endif
        _searchCatalog = State(initialValue: BrowserSearchCatalog(core: browser.core))
    }

    var body: some View {
        #if os(macOS)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SectionID.allCases) { section in
                        let isSelected = selection == section
                        Button {
                            selection = section
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: section.symbol)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                    .frame(width: 18)
                                Text(section.title)
                                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.85))
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.primary.opacity(0.10))
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
                .frame(width: 186)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 0.5)

                sectionView(for: selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .onChange(of: initialSection) { _, newValue in
                selection = newValue
            }
        #else
            Group {
                if horizontalSizeClass == .regular {
                    NavigationSplitView {
                        List(SectionID.allCases, selection: $splitSelection) { section in
                            Label(section.title, systemImage: section.symbol)
                                .tag(section)
                        }
                        .navigationTitle("Settings")
                    } detail: {
                        let activeSection = splitSelection ?? .general
                        sectionView(for: activeSection)
                            .navigationTitle(activeSection.title)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                if let onDismiss {
                                    ToolbarItem(placement: .confirmationAction) {
                                        Button("Done", action: onDismiss)
                                    }
                                }
                            }
                    }
                } else {
                    NavigationStack(path: $compactPath) {
                        List {
                            ForEach(SectionID.allCases) { section in
                                NavigationLink(value: section) {
                                    Label(section.title, systemImage: section.symbol)
                                }
                            }
                        }
                        .navigationTitle("Settings")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            if let onDismiss {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done", action: onDismiss)
                                }
                            }
                        }
                        .navigationDestination(for: SectionID.self) { section in
                            sectionView(for: section)
                                .navigationTitle(section.title)
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    if let onDismiss {
                                        ToolbarItem(placement: .confirmationAction) {
                                            Button("Done", action: onDismiss)
                                        }
                                    }
                                }
                        }
                    }
                }
            }
            .onChange(of: initialSection) { _, newValue in
                splitSelection = newValue
                compactPath = newValue == .general ? [] : [newValue]
            }
        #endif
    }

    @ViewBuilder
    private func sectionView(for section: SectionID) -> some View {
        switch section {
        case .general:
            OrbitGeneralSettingsPane(browser: browser, searchCatalog: searchCatalog)
        case .adBlocker:
            OrbitAdBlockerSettingsPane(browser: browser, core: browser.core, filterListUpdater: filterListUpdater)
        case .spaces:
            OrbitSpacesSettingsPane(browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter)
        #if os(macOS)
            case .extensions:
                OrbitExtensionsSettingsPane(browser: browser, spaceAccess: spaceAccess)
        #endif
        case .aiAndMemory:
            OrbitAIMemorySettingsPane(browser: browser, ohm: ohm)
        case .devices:
            OrbitDevicesSettingsPane(ohm: ohm)
        case .passwords:
            OrbitVaultSettingsPane(browser: browser, spaceAccess: spaceAccess)
        case .privacy:
            OrbitPrivacySettingsPane(browser: browser, spaceAccess: spaceAccess)
        }
    }
}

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
                Image(nsImage: preview)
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

        private var preview: NSImage {
            if selected == BrowserMacCustomAppIcon.name, !BrowserMacAppIconAssets.usesSystemAppearance {
                let mode = dock.defaults.string(forKey: BrowserMacAppIconAssets.appearancePreferenceKey)
                let scheme = BrowserMacAppIconAssets.colorScheme(for: BrowserMacAppIconAssets.appearance(named: mode))
                return custom.image(for: scheme, side: 52)
            }
            return BrowserMacAppIconAssets.image(named: selected, in: .main, defaults: dock.defaults)
                ?? BrowserMacAppIconAssets.defaultIcon(in: .main)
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
                guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
                var face = custom.picked
                face[keyPath: key] = .init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
                let replacement = BrowserMacCustomAppIcon(colors: face)
                if dock.wear(replacement) { custom = replacement }
            }
        }
    }
#endif

private struct OrbitGeneralSettingsPane: View {
    let browser: BrowserStore
    let searchCatalog: BrowserSearchCatalog
    @State private var appearance = BrowserDeviceAppearanceStore.shared
    @State private var engineFailure: String?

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
                #endif
            }

            Section("Search") {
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

                    if !engineRules.isEmpty {
                        ForEach(engineRules, id: \.origin) { rule in
                            HStack {
                                Text(rule.origin.displayName)
                                Spacer()
                                Text(rule.engine.title)
                                    .foregroundStyle(.secondary)
                                Button("Remove", systemImage: "minus.circle") {
                                    _ = try? browser.core.send(ForgetEngineRule(origin: rule.origin))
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

    private func selectDefaultEngine(_ engine: EngineKind?) {
        do {
            try browser.core.send(SelectDefaultEngine(engine: engine))
            engineFailure = nil
        } catch {
            engineFailure = error.localizedDescription
        }
    }
}

// MARK: - Ad Blocker

private struct OrbitAdBlockerSettingsPane: View {
    let browser: BrowserStore
    let core: OhmKernel
    let filterListUpdater: BrowserFilterListUpdater?

    @State private var isUpdatingLists = false
    @State private var updateStatus: String?
    @State private var updateFailed = false
    @State private var newExceptionDomain = ""
    @State private var exceptionError: String?

    private var blockingSites: [SiteContentBlocking] {
        var seen = Set<SiteOrigin>()
        return core.state.blockingSites.filter { seen.insert($0.origin).inserted }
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

            Section("Site Exceptions (Blocking Off)") {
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
                                    SetSiteContentBlocking(spaceID: site.spaceID, origin: site.origin, blocks: true)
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
        let raw = newExceptionDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        guard let spaceID = browser.selectedSpaceID ?? browser.spaceModels.first?.id else {
            exceptionError = String(localized: "No active Space available.")
            return
        }
        let candidate = raw.contains("://") ? raw : "https://\(raw)"
        guard let url = URL(string: candidate),
            url.webScheme != nil,
            let origin = SiteOrigin(url: url),
            origin.host.contains(".") || origin.host == "localhost"
        else {
            exceptionError = String(localized: "Enter a valid domain such as example.com.")
            return
        }
        do {
            try core.send(SetSiteContentBlocking(spaceID: spaceID, origin: origin, blocks: false))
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

private struct OrbitSpacesSettingsPane: View {
    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting

    @State private var renamingSpace: SpaceModel?
    @State private var draftName = ""
    @State private var deletingSpace: SpaceModel?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                ForEach(browser.spaceModels) { space in
                    HStack(spacing: 10) {
                        Image(systemName: space.settings.symbol)
                            .frame(width: 20)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(space.settings.name)
                                    .fontWeight(.medium)
                                if browser.selectedSpaceID == space.id {
                                    Text("Active")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(.secondary.opacity(0.16), in: Capsule())
                                }
                            }
                            Text("Isolated browsing profile")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Rename") {
                            renamingSpace = space
                            draftName = space.settings.name
                        }
                        .buttonStyle(.borderless)
                        if browser.spaceModels.count > 1 {
                            Button(role: .destructive) {
                                deletingSpace = space
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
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
                }
                .formStyle(.grouped)
                .navigationTitle("Rename Space")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { renamingSpace = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                browser.updateSpaceIdentity(
                                    space.id,
                                    name: trimmed,
                                    symbol: space.settings.symbol,
                                    accent: space.settings.accent
                                )
                            }
                            renamingSpace = nil
                        }
                        .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .frame(minWidth: 320, minHeight: 160)
        }
        .confirmationDialog(
            "Delete “\(deletingSpace?.settings.name ?? "")”?",
            isPresented: Binding(get: { deletingSpace != nil }, set: { if !$0 { deletingSpace = nil } }),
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
}

// MARK: - Extensions (macOS)

#if os(macOS)
    private struct OrbitExtensionsSettingsPane: View {
        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController
        @State private var selectedSpaceID: UUID?

        private var selectedSpace: SpaceModel? {
            browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
        }

        var body: some View {
            Form {
                if browser.spaceModels.count > 1 {
                    Section("Space") {
                        Picker("Space", selection: $selectedSpaceID) {
                            ForEach(browser.spaceModels) { space in
                                Text(space.settings.name).tag(Optional(space.id))
                            }
                        }
                    }
                }
                #if OHM_CHROMIUM_HOST
                    if let space = selectedSpace {
                        BrowserExtensionsView(space: space.identity, store: ChromiumComposition.extensions)
                            .id(space.profileID)
                    }
                #else
                    Section("Manifest V3 Extensions") {
                        Text("Chromium MV3 extensions are managed when running with the Chromium engine host.")
                            .foregroundStyle(.secondary)
                    }
                #endif
            }
            .formStyle(.grouped)
            .onAppear {
                if selectedSpaceID == nil { selectedSpaceID = browser.selectedSpaceID }
            }
        }
    }
#endif

// MARK: - AI & Memory

private struct OrbitAIMemorySettingsPane: View {
    let browser: BrowserStore
    let ohm: OhmIntelligenceHost?

    @State private var memoryQuery = ""
    @State private var memoryNotes: [BrowserMemoryBlockRow] = []
    #if os(macOS)
        @AppStorage("ohm.ask.autoLearnSiteSkills") private var autoLearnSiteSkills = true
    #else
        @AppStorage("ohm.ask.attachesPage") private var attachesPageByDefault = true
        @AppStorage("ohm.ask.defaultMac") private var defaultMacIDRaw = ""
    #endif

    var body: some View {
        Form {
            #if os(macOS)
                if let ask = ohm?.intelligence?.ask {
                    askSections(ask)
                    trustSection(ask)
                    OrbitCommandLineSettings(failure: ohm?.commandLineFailure)
                    if let routines = ohm?.intelligence?.routines {
                        routinesSection(routines)
                    }
                } else {
                    Section("Ask") {
                        ProgressView("Starting Ohm intelligence…")
                    }
                }
            #else
                if let deviceLink = ohm?.intelligence?.deviceLink {
                    mobileAskSection(deviceLink)
                } else {
                    Section("Ask") {
                        ProgressView("Starting Ohm intelligence…")
                    }
                }
            #endif

            if let memory = ohm?.intelligence?.memory {
                memorySections(memory)
            }
        }
        .formStyle(.grouped)
        .task {
            guard let intel = ohm?.activate() else { return }
            #if os(macOS)
                if intel.ask.providers.isEmpty {
                    await intel.ask.refreshProviders()
                }
            #endif
            intel.memory.access = BrowserMemoryAccess(
                spaceID: browser.selectedSpaceID,
                isPrivate: browser.isPrivateBrowsing
            )
            await intel.memory.refresh()
            memoryNotes = await intel.memory.blocks(matching: memoryQuery)
        }
    }

    #if os(macOS)
        @ViewBuilder
        private func askSections(_ ask: AskSessionStore) -> some View {
            let provider = ask.provider(ask.defaultProviderID)
            let model = provider?.models.first { $0.id == ask.defaultModelID } ?? provider?.defaultModel

            Section("Ask Agent") {
                if ask.providers.isEmpty {
                    Text("No local coding agents detected yet.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker(
                        "Default Agent",
                        selection: Binding(
                            get: { ask.defaultProviderID },
                            set: { id in
                                let nextModel = ask.provider(id)?.defaultModel
                                ask.defaultProviderID = id
                                ask.defaultModelID = nextModel?.id
                                ask.defaultEffortID = nextModel?.defaultEffortID
                            }
                        )
                    ) {
                        ForEach(ask.providers) { p in
                            Text(p.title).tag(Optional(p.id))
                        }
                    }

                    if let provider, !provider.models.isEmpty {
                        Picker(
                            "Default Model",
                            selection: Binding(
                                get: { model?.id },
                                set: { id in
                                    let nextModel = provider.models.first { $0.id == id }
                                    ask.defaultModelID = id
                                    ask.defaultEffortID = nextModel?.defaultEffortID
                                }
                            )
                        ) {
                            ForEach(provider.models) { m in
                                Text(m.title).tag(Optional(m.id))
                            }
                        }
                    }

                    if let model, model.efforts.count > 1 {
                        Picker(
                            "Reasoning Effort",
                            selection: Binding(
                                get: { ask.defaultEffortID },
                                set: { ask.defaultEffortID = $0 }
                            )
                        ) {
                            ForEach(model.efforts) { e in
                                Text(e.title).tag(Optional(e.id))
                            }
                        }
                    }
                }

                Toggle(
                    "Allow agents to edit files and run commands",
                    isOn: Binding(
                        get: { ask.grantsFullAccess },
                        set: { ask.grantsFullAccess = $0 }
                    )
                )

                Toggle("Auto-learn site skills", isOn: $autoLearnSiteSkills)

                HStack {
                    Spacer()
                    if ask.isRefreshingProviders {
                        ProgressView().controlSize(.small)
                    }
                    Button("Refresh Agents") {
                        Task { await ask.refreshProviders() }
                    }
                    .disabled(ask.isRefreshingProviders)
                }
            }
        }

        @ViewBuilder
        private func trustSection(_ ask: AskSessionStore) -> some View {
            Section {
                Picker(
                    "Agents May",
                    selection: Binding(get: { ask.trust.dial }, set: { ask.trust.dial = $0 })
                ) {
                    ForEach(TrustDialMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                ForEach(ask.trust.trustedSites, id: \.self) { site in
                    LabeledContent(site) {
                        Button("Remove", systemImage: "minus.circle") { ask.trust.distrust(site) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Agent Permissions")
            } footer: {
                Text(
                    "\(ask.trust.dial.subtitle) On sites you always allow, agents act without asking. Sending, submitting, paying and anything that can’t be undone always asks first."
                )
            }
        }

        @ViewBuilder
        private func routinesSection(_ routines: OhmRoutineScheduler) -> some View {
            Section {
                let list = routines.list()
                if list.isEmpty {
                    Text("No routines yet. Ask an agent to do something on a schedule.")
                        .foregroundStyle(.secondary)
                }
                ForEach(list) { routine in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: routine.title).fontWeight(.medium)
                            Text(verbatim: routineStatus(routine, running: routines.inFlight.contains(routine.id)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Button(
                            routine.isEnabled ? "Pause" : "Resume",
                            systemImage: routine.isEnabled ? "pause.circle" : "play.circle"
                        ) {
                            routine.isEnabled ? routines.pause(id: routine.id) : routines.resume(id: routine.id)
                        }
                        Button("Run Now", systemImage: "arrow.clockwise") {
                            Task { await routines.runNow(id: routine.id) }
                        }
                        .disabled(!routine.isEnabled || routines.inFlight.contains(routine.id))
                        Button("Delete", systemImage: "trash") { routines.delete(id: routine.id) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            } header: {
                Text("Routines")
            }
        }

        private func routineStatus(_ routine: OhmRoutine, running: Bool) -> String {
            let schedule = routine.schedule.displayLabel
            if running { return "\(schedule) · \(RoutineRunStatus.running.label)" }
            guard routine.isEnabled else { return "\(schedule) · Paused. \(routine.lastSummary ?? "")" }
            let next = routine.nextFireAt.map { " · Next \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            return "\(schedule)\(next) · \(routine.lastStatus.label)"
        }
    #else
        @ViewBuilder
        private func mobileAskSection(_ deviceLink: DeviceLinkSessionStore) -> some View {
            Section {
                Toggle("Attach Current Page by Default", isOn: $attachesPageByDefault)

                if deviceLink.pairedMacs.isEmpty {
                    Text("Pair a Mac in Settings → Devices to run Ask from this device.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker(
                        "Default Mac",
                        selection: Binding(
                            get: {
                                if let saved = UUID(uuidString: defaultMacIDRaw),
                                    deviceLink.pairedMacs.contains(where: { $0.id == saved })
                                {
                                    return saved
                                }
                                return deviceLink.pairedMacs.first?.id ?? UUID()
                            },
                            set: { defaultMacIDRaw = $0.uuidString }
                        )
                    ) {
                        ForEach(deviceLink.pairedMacs) { mac in
                            Text(mac.isReachable ? mac.name : "\(mac.name) (Offline)")
                                .tag(mac.id)
                        }
                    }
                }
            } header: {
                Text("Ask via Linked Mac")
            } footer: {
                Text("Ask runs on your paired Mac over Device Link and respects its agent and workspace permissions.")
            }
        }
    #endif

    @ViewBuilder
    private func memorySections(_ memory: MemorySessionStore) -> some View {
        Section("Memory Vault") {
            if let summary = memory.summary {
                LabeledContent("Shared Notes", value: "\(summary.sharedNotes)")
                LabeledContent("Space Notes", value: "\(summary.spaceNotes)")
                #if os(macOS)
                    if let vaultURL = summary.vaultURL {
                        Button("Reveal Vault in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([vaultURL])
                        }
                    }
                #endif
            }

            TextField("Filter memory notes…", text: $memoryQuery)
                .onChange(of: memoryQuery) { _, query in
                    Task { memoryNotes = await memory.blocks(matching: query) }
                }

            if memoryNotes.isEmpty {
                Text("No saved memory notes")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(memoryNotes.prefix(30)) { note in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.title)
                                .fontWeight(.medium)
                            Text(note.excerpt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Forget", role: .destructive) {
                            Task {
                                await memory.forget(blockID: note.id)
                                memoryNotes = await memory.blocks(matching: memoryQuery)
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }
}

// MARK: - Command Line (macOS)

#if os(macOS)
    /// The `ohm` command line tool: whether it reaches Ohm, the skill that
    /// teaches coding agents to use it, and whether agents may use other apps.
    private struct OrbitCommandLineSettings: View {
        // MARK: - Variables

        /// Why the running Ohm can't listen for the tool, if it can't.
        let failure: String?

        @AppStorage(OhmMacExternalAgentHost.enabledKey) private var isEnabled = false
        @AppStorage(OhmMacComputer.enabledKey) private var usesComputer = false
        @State private var link = CLISymlinkStatus.missing
        @State private var linkFailure: String?
        /// Nil until the first scan answers.
        @State private var skills: [ManagedSkillTargetStatus]?
        @State private var isUpdatingSkills = false
        @State private var skillFailure: String?
        @State private var controlsApps = false
        @State private var recordsScreen = false

        private let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path
        /// A test launch shares the person's preferences and home folder, so
        /// it never changes them.
        private let isIsolated = BrowserLaunchEnvironment.current.requiresIsolation

        // MARK: - Body

        var body: some View {
            Section {
                Toggle(isOn: Binding(get: { isEnabled }, set: setEnabled)) {
                    Text("Use Ohm from the Command Line")
                    Text(verbatim: linkSummary)
                }
                .disabled(isIsolated)
                if let failure = failure ?? linkFailure {
                    Text(verbatim: failure).font(.caption).foregroundStyle(.red)
                }

                ForEach(skills ?? []) { skill in
                    LabeledContent {
                        Text(title(of: skill.state))
                    } label: {
                        Text("\(skill.agentName) Skill")
                    }
                    .help(skill.destinationPath)
                }
                HStack {
                    if let skillFailure {
                        Text(verbatim: skillFailure).font(.caption).foregroundStyle(.red)
                    }
                    Spacer()
                    if isUpdatingSkills || skills == nil { ProgressView().controlSize(.small) }
                    Button("Install / Refresh Skills") { Task { await installSkills() } }
                        .disabled(isIsolated || isUpdatingSkills || skills == nil)
                }

                Toggle(isOn: $usesComputer) {
                    Text("Allow Desktop Computer Use")
                    Text("Agents can see and control your other apps, except password managers and password fields.")
                }
                .disabled(isIsolated)
                if usesComputer {
                    permissionRow("Accessibility", isAllowed: controlsApps, pane: "Privacy_Accessibility") {
                        // Puts Ohm in the pane's list, so the person only has to turn it on.
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    }
                    permissionRow("Screen Recording", isAllowed: recordsScreen, pane: "Privacy_ScreenCapture") {
                        _ = CGRequestScreenCaptureAccess()
                    }
                }
            } header: {
                Text("Command Line")
            } footer: {
                Text("Agents that run ohm follow Agent Permissions. Only programs on your account can connect.")
            }
            .task {
                refresh()
                let found = await Task.detached(priority: .utility) { ExternalAgentSetup.skillsStatus() }.value
                if !isUpdatingSkills { skills = found }
            }
            // The person comes back from System Settings with the answer changed.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
        }

        private func permissionRow(
            _ title: LocalizedStringKey, isAllowed: Bool, pane: String, request: @escaping () -> Void
        ) -> some View {
            LabeledContent(title) {
                if isAllowed {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                } else {
                    Button("Open System Settings…") {
                        request()
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }

        // MARK: - Actions

        private var linkSummary: String {
            switch link {
            case .linked: String(localized: "Installed at ~/.local/bin/ohm")
            case .missing: String(localized: "Installs ohm in ~/.local/bin")
            case .linkedElsewhere(let path): String(localized: "~/.local/bin/ohm opens another copy of Ohm: \(path)")
            case .foreign(let path):
                String(localized: "~/.local/bin/ohm belongs to another app, so Ohm left it alone: \(path)")
            case .occupied: String(localized: "~/.local/bin/ohm is a file Ohm didn’t make, so Ohm left it alone")
            }
        }

        private func title(of state: ManagedSkillTargetStatus.State) -> LocalizedStringKey {
            switch state {
            case .installed: "Installed"
            case .stale: "Update Available"
            case .edited: "Edited by You"
            case .foreign: "Managed by You"
            case .removedByUser: "Removed by You"
            case .notInstalled: "Not Installed"
            case .agentNotDetected: "Agent Not Found"
            }
        }

        private func refresh() {
            link = ExternalAgentSetup().cliSymlinkStatus(expectedTarget: tool)
            controlsApps = AXIsProcessTrusted()
            recordsScreen = CGPreflightScreenCaptureAccess()
        }

        /// Opens or closes Ohm to the tool, and links or unlinks it. A path
        /// something else holds is left alone: the tool still works from the app.
        private func setEnabled(_ enabled: Bool) {
            isEnabled = enabled
            linkFailure = nil
            let setup = ExternalAgentSetup()
            do {
                if enabled {
                    try setup.installCLISymlink(from: tool)
                } else {
                    try setup.removeCLISymlink(from: tool)
                }
            } catch ExternalAgentSetupError.pathOccupied {
                // The toggle's own summary says what is there.
            } catch {
                linkFailure = error.localizedDescription
            }
            refresh()
        }

        private func installSkills() async {
            isUpdatingSkills = true
            skillFailure = nil
            let (found, failure) = await Task.detached(priority: .userInitiated) {
                () -> ([ManagedSkillTargetStatus], String?) in
                do {
                    return (try ExternalAgentSetup.installSkillsAuto(), nil)
                } catch {
                    return (ExternalAgentSetup.skillsStatus(), error.localizedDescription)
                }
            }.value
            skills = found
            skillFailure = failure
            isUpdatingSkills = false
        }
    }
#endif

// MARK: - Devices (Device Link)

private struct OrbitDevicesSettingsPane: View {
    let ohm: OhmIntelligenceHost?

    @State private var pairingNearbyMac: BrowserNearbyDevice?
    @State private var pairingCode = ""

    private var sanitizedPairingCode: String {
        pairingCode.filter(\.isNumber)
    }

    var body: some View {
        Form {
            if let deviceLink = ohm?.intelligence?.deviceLink {
                if deviceLink.canHost {
                    Section("Host on This Mac") {
                        Toggle(
                            "Allow Linked Devices",
                            isOn: Binding(
                                get: { deviceLink.isHosting },
                                set: { isOn in Task { await deviceLink.setHosting(isOn) } }
                            )
                        )
                        if deviceLink.isHosting {
                            if let invite = deviceLink.invite {
                                LabeledContent("Pairing Code", value: invite.code)
                                HStack {
                                    Text(invite.url.absoluteString)
                                        .font(.caption.monospaced())
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Button("Copy Link") {
                                        copyToClipboard(invite.url.absoluteString)
                                    }
                                    Button("Cancel") {
                                        Task { await deviceLink.cancelPairing() }
                                    }
                                }
                            } else {
                                Button("Show Pairing Invite") {
                                    Task { await deviceLink.beginPairing() }
                                }
                            }
                        }
                    }
                }

                let pairedIDStrings = Set(deviceLink.paired.map { $0.id.uuidString.lowercased() })
                let pairedNames = Set(deviceLink.paired.map { $0.name.lowercased() })
                let unlinkedNearby = deviceLink.nearby.filter {
                    !pairedIDStrings.contains($0.id.lowercased()) && !pairedNames.contains($0.name.lowercased())
                }
                Section {
                    if unlinkedNearby.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Looking for nearby Macs running Ohm…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(unlinkedNearby) { mac in
                            HStack {
                                Label(mac.name, systemImage: mac.symbol)
                                Spacer()
                                Button("Connect") {
                                    pairingCode = ""
                                    pairingNearbyMac = mac
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(deviceLink.lifecycle == .linking)
                            }
                        }
                    }

                    HStack {
                        Text("Have an invite link?")
                            .foregroundStyle(.secondary)
                        Spacer()
                        PasteButton(payloadType: String.self) { items in
                            guard let raw = items.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                                !raw.isEmpty
                            else { return }
                            Task { _ = await deviceLink.link(using: raw) }
                        }
                        .disabled(deviceLink.lifecycle == .linking)
                    }

                    if deviceLink.lifecycle == .linking {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Connecting…")
                                .foregroundStyle(.secondary)
                        }
                    } else if case .failed(let message) = deviceLink.lifecycle {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Pair a Mac")
                } footer: {
                    Text(
                        "On your Mac, open Ohm Settings → Devices, turn on Allow Linked Devices, and tap Show Pairing Invite."
                    )
                }

                Section("Linked Devices") {
                    if deviceLink.paired.isEmpty {
                        Text("No linked devices")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(deviceLink.paired) { device in
                            HStack {
                                Label(device.name, systemImage: device.symbol)
                                Spacer()
                                Text(device.isReachable ? "Online" : "Offline")
                                    .font(.caption)
                                    .foregroundStyle(device.isReachable ? .green : .secondary)
                                Button("Remove", role: .destructive) {
                                    Task { await deviceLink.revoke(device.id) }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            } else {
                Section("Devices") {
                    ProgressView("Starting Device Link…")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $pairingNearbyMac) { mac in
            nearbyPairingSheet(for: mac)
        }
        .task {
            let deviceLink = ohm?.activate().deviceLink
            deviceLink?.startBrowsingNearby()
        }
        .onDisappear {
            ohm?.intelligence?.deviceLink.stopBrowsingNearby()
        }
    }

    @ViewBuilder
    private func nearbyPairingSheet(for mac: BrowserNearbyDevice) -> some View {
        let deviceLink = ohm?.intelligence?.deviceLink
        let isLinking = deviceLink?.lifecycle == .linking

        NavigationStack {
            Form {
                Section {
                    LabeledContent("Mac", value: mac.name)
                    TextField("6-digit code", text: $pairingCode)
                        .font(.title3.monospacedDigit())
                        #if os(iOS)
                            .keyboardType(.numberPad)
                        #endif
                        .disabled(isLinking)
                } footer: {
                    Text("Enter the 6-digit pairing code shown on \(mac.name).")
                }

                if isLinking {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Connecting to \(mac.name)…")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if case .failed(let message) = deviceLink?.lifecycle {
                    Section {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Connect to Mac")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        pairingNearbyMac = nil
                    }
                    .disabled(isLinking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") {
                        guard let deviceLink else { return }
                        let code = sanitizedPairingCode
                        Task {
                            if await deviceLink.link(nearby: mac.id, code: code) != nil {
                                pairingNearbyMac = nil
                            }
                        }
                    }
                    .disabled(isLinking || sanitizedPairingCode.count < 6)
                }
            }
        }
        .frame(minWidth: 320, minHeight: 220)
    }

    private func copyToClipboard(_ value: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        #elseif os(iOS)
            UIPasteboard.general.string = value
        #endif
    }
}

// MARK: - Privacy & Website Data

private struct OrbitPrivacySettingsPane: View {
    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController

    @State private var selectedSpaceID: UUID?
    @State private var range = BrowsingDataRange.lastHour
    @State private var categories = Set(BrowsingDataCategory.all)
    @State private var isClearing = false
    @State private var clearOutcome: String?
    @State private var websiteData: BrowserWebsiteDataList?

    private var selectedSpace: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    var body: some View {
        Form {
            if browser.spaceModels.count > 1 {
                Section("Space") {
                    Picker("Space", selection: $selectedSpaceID) {
                        ForEach(browser.spaceModels) { space in
                            Text(space.settings.name).tag(Optional(space.id))
                        }
                    }
                }
            }

            if let space = selectedSpace {
                Section("Clear Browsing Data") {
                    Picker("Time Range", selection: $range) {
                        ForEach(BrowsingDataRange.all, id: \.self) { r in
                            Text(r.title).tag(r)
                        }
                    }
                    ForEach(BrowsingDataCategory.all, id: \.self) { category in
                        Toggle(
                            isOn: Binding(
                                get: { categories.contains(category) },
                                set: { isOn in
                                    if isOn { categories.insert(category) } else { categories.remove(category) }
                                }
                            )
                        ) {
                            Text(category.title)
                        }
                    }
                    HStack {
                        if let clearOutcome {
                            Text(clearOutcome)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Clear Data", role: .destructive) {
                            Task { await clearData(in: space) }
                        }
                        .disabled(categories.isEmpty || isClearing)
                    }
                }

                Section("Website Data") {
                    if let websiteData {
                        if let sites = websiteData.sites {
                            if sites.isEmpty {
                                Text("No stored website data")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(sites.prefix(40), id: \.site) { site in
                                    HStack {
                                        Text(site.site)
                                            .lineLimit(1)
                                        Spacer()
                                        Button("Remove", role: .destructive) {
                                            Task { await websiteData.remove([site]) }
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                }
                                Button("Remove All Website Data", role: .destructive) {
                                    Task { await websiteData.removeAll() }
                                }
                                .disabled(websiteData.isRemoving)
                            }
                        } else {
                            ProgressView()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if selectedSpaceID == nil { selectedSpaceID = browser.selectedSpaceID }
        }
        .task(id: selectedSpace?.profileID) {
            guard let space = selectedSpace, !spaceAccess.isLocked(space) else {
                websiteData = nil
                return
            }
            let list = BrowserWebsiteDataList(
                core: browser.core,
                profileID: space.profileID,
                ephemeral: browser.isPrivateBrowsing
            )
            websiteData = list
            await list.read()
        }
    }

    private func clearData(in space: SpaceModel) async {
        let chosen = BrowsingDataCategory.all.filter(categories.contains)
        guard !chosen.isEmpty, !isClearing else { return }
        isClearing = true
        defer { isClearing = false }
        var ok = true
        if chosen.contains(where: \.clearsHistory) {
            ok = browser.clearHistory(in: space.id, range: range)
        }
        let erased = await browser.core.deleteData(
            DeleteBrowsingData(
                requestID: UUID(),
                profileID: space.profileID,
                ephemeral: browser.isPrivateBrowsing,
                range: range,
                categories: chosen
            )
        )
        clearOutcome = (ok && erased) ? String(localized: "Cleared") : String(localized: "Couldn’t clear everything")
        await websiteData?.read()
    }
}
