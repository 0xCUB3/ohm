import OhmCore
import SwiftUI

extension EnvironmentValues {
    @Entry var filterListUpdater: BrowserFilterListUpdater?
}
#if os(macOS)
    import OhmAgentRuntime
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
            case .aiAndMemory: String(localized: "Providers")
            case .devices: String(localized: "Devices")
            case .passwords: String(localized: "Passwords & Vault")
            case .privacy: String(localized: "Privacy")
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape.fill"
            case .adBlocker: "shield.lefthalf.filled"
            case .spaces: "square.grid.2x2.fill"
            #if os(macOS)
                case .extensions: "puzzlepiece.extension.fill"
            #endif
            case .aiAndMemory: "cpu.fill"
            case .devices: "laptopcomputer.and.iphone"
            case .passwords: "key.fill"
            case .privacy: "hand.raised.fill"
            }
        }

        var tileColor: Color {
            switch self {
            case .general: .accentColor
            case .spaces: Color(red: 0.27, green: 0.52, blue: 0.90)
            case .adBlocker: Color(red: 0.18, green: 0.64, blue: 0.44)
            #if os(macOS)
                case .extensions: Color(red: 0.88, green: 0.52, blue: 0.18)
            #endif
            case .aiAndMemory: Color(red: 0.44, green: 0.36, blue: 0.88)
            case .devices: Color(red: 0.14, green: 0.62, blue: 0.68)
            case .passwords: Color(red: 0.84, green: 0.60, blue: 0.16)
            case .privacy: Color(red: 0.20, green: 0.66, blue: 0.40)
            }
        }

        private var searchKeywords: [String] {
            switch self {
            case .general:
                [
                    "appearance", "theme", "dark", "light", "app icon", "sidebar", "favorites",
                    "search", "search engine", "command bar", "browser engine", "engine", "webkit",
                    "chromium", "shortcut", "shortcuts", "thread rows", "working",
                ]
            case .adBlocker:
                [
                    "ad block", "adblock", "ad blocker", "blocker", "content blocking", "filter",
                    "filter lists", "exception", "exceptions", "tracker", "trackers",
                ]
            case .spaces:
                [
                    "space", "spaces", "profile", "profiles", "cookies", "isolated", "workspace",
                    "rename", "delete",
                ]
            #if os(macOS)
                case .extensions:
                    [
                        "extension", "extensions", "addon", "add-on", "plugin", "mv3", "manifest",
                        "chromium",
                    ]
            #endif
            case .aiAndMemory:
                [
                    "provider", "providers", "ai", "ask", "agent", "agents", "antigravity",
                    "codex", "claude", "acp", "api key", "auth", "sign in", "login", "account",
                    "oauth", "model", "effort", "memory", "vault", "notes", "cli", "skills",
                    "computer use", "permissions", "gcp", "vertex", "shortcut",
                ]
            case .devices:
                [
                    "device", "devices", "sync", "link", "device link", "pair", "pairing", "mac",
                    "iphone", "ipad", "handoff", "network", "nearby", "invite",
                ]
            case .passwords:
                [
                    "password", "passwords", "vault", "passkey", "passkeys", "totp", "2fa",
                    "otp", "autofill", "credentials", "login", "keychain", "import", "cxf",
                ]
            case .privacy:
                [
                    "privacy", "security", "clear", "browsing data", "history", "cache", "cookies",
                    "website data", "passwords", "storage", "remove",
                ]
            }
        }

        struct SidebarGroup: Identifiable {
            let id: String
            let title: String
            let items: [SectionID]
        }

        static var sidebarGroups: [SidebarGroup] {
            #if os(macOS)
                let browserItems: [SectionID] = [.general, .spaces, .adBlocker, .extensions]
            #else
                let browserItems: [SectionID] = [.general, .spaces, .adBlocker]
            #endif
            return [
                SidebarGroup(id: "browser", title: String(localized: "Browser"), items: browserItems),
                SidebarGroup(id: "agents", title: String(localized: "Agents"), items: [.aiAndMemory, .devices]),
                SidebarGroup(id: "privacy", title: String(localized: "Privacy"), items: [.passwords, .privacy]),
            ]
        }

        func matchesSearch(_ normalizedQuery: String, groupTitle: String) -> Bool {
            if normalizedQuery.isEmpty { return true }
            if title.lowercased().contains(normalizedQuery) { return true }
            if groupTitle.lowercased().contains(normalizedQuery) { return true }
            return searchKeywords.contains { $0.contains(normalizedQuery) }
        }

        static func filteredSidebarGroups(matching query: String) -> [SidebarGroup] {
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized.isEmpty { return sidebarGroups }
            return sidebarGroups.compactMap { group in
                let matches = group.items.filter { $0.matchesSearch(normalized, groupTitle: group.title) }
                guard !matches.isEmpty else { return nil }
                return SidebarGroup(id: group.id, title: group.title, items: matches)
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
    #if os(macOS)
        @State private var searchQuery = ""
        @State private var history: [SectionID]
        @State private var historyIndex: Int = 0
        @FocusState private var isSearchFocused: Bool
    #else
        @State private var mobileSearchQuery = ""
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
        #if os(macOS)
            _history = State(initialValue: [initialSection])
        #else
            _splitSelection = State(initialValue: initialSection)
            _compactPath = State(initialValue: initialSection == .general ? [] : [initialSection])
        #endif
        _searchCatalog = State(initialValue: BrowserSearchCatalog(core: browser.core))
    }

    var body: some View {
        #if os(macOS)
            let filteredGroups = SectionID.filteredSidebarGroups(matching: searchQuery)

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    OrbitWindowDragArea()
                        .frame(height: 40)

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("Search", text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .focused($isSearchFocused)
                            .onSubmit {
                                if let topMatch = filteredGroups.first?.items.first {
                                    navigate(to: topMatch)
                                }
                            }
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("Clear search")
                            .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)

                    if filteredGroups.isEmpty {
                        VStack {
                            Spacer()
                            Text("No results")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(filteredGroups) { group in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.title)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                            .padding(.horizontal, 10)
                                            .padding(.bottom, 3)

                                        ForEach(group.items) { section in
                                            OrbitSettingsSidebarRow(
                                                section: section,
                                                isSelected: selection == section
                                            ) {
                                                navigate(to: section)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 4)
                            .padding(.bottom, 16)
                        }
                    }
                }
                .frame(width: 208)
                .background {
                    Rectangle().fill(OrbitSettingsPlatform.underPageBackgroundColor.opacity(0.14))
                }

                Rectangle()
                    .fill(OrbitSettingsPlatform.separatorColor.opacity(0.45))
                    .frame(width: 0.5)

                VStack(spacing: 0) {
                    ZStack {
                        OrbitWindowDragArea()
                        HStack(spacing: 12) {
                            HStack(spacing: 0) {
                                Button(action: goBack) {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(canGoBack ? Color.primary : Color.primary.opacity(0.28))
                                        .frame(width: 24, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canGoBack)
                                .help("Back")
                                .accessibilityLabel("Back")

                                Rectangle()
                                    .fill(Color.primary.opacity(0.08))
                                    .frame(width: 0.5, height: 12)

                                Button(action: goForward) {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(canGoForward ? Color.primary : Color.primary.opacity(0.28))
                                        .frame(width: 24, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canGoForward)
                                .help("Forward")
                                .accessibilityLabel("Forward")
                            }
                            .padding(.horizontal, 2)
                            .frame(height: 26)
                            .background {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.045))
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                            }

                            HStack(spacing: 6) {
                                Text("Settings")
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(.secondary)
                                Text("/")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.quaternary)
                                Text(selection.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.primary)
                            }
                            .allowsHitTesting(false)

                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 16)
                        .padding(.trailing, 28)
                    }
                    .frame(height: 40)

                    Rectangle()
                        .fill(OrbitSettingsPlatform.separatorColor.opacity(0.4))
                        .frame(height: 0.5)

                    sectionView(for: selection)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(OrbitSettingsPlatform.windowBackgroundColor)
            }
            .background {
                ZStack {
                    Button("") { isSearchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                    Button("") { goBack() }
                        .keyboardShortcut("[", modifiers: .command)
                        .disabled(!canGoBack)
                    Button("") { goForward() }
                        .keyboardShortcut("]", modifiers: .command)
                        .disabled(!canGoForward)
                }
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .ignoresSafeArea(.container, edges: .top)
            .onChange(of: initialSection) { _, newValue in
                navigate(to: newValue)
            }
            .onChange(of: searchQuery) { _, query in
                let matches = SectionID.filteredSidebarGroups(matching: query).flatMap(\.items)
                if !matches.isEmpty, !matches.contains(selection), let first = matches.first {
                    navigate(to: first)
                }
            }
        #else
            let filteredGroups = SectionID.filteredSidebarGroups(matching: mobileSearchQuery)
            Group {
                if horizontalSizeClass == .regular {
                    NavigationSplitView {
                        List(selection: $splitSelection) {
                            ForEach(filteredGroups) { group in
                                Section(group.title) {
                                    ForEach(group.items) { section in
                                        HStack(spacing: 12) {
                                            OrbitSettingsIconTile(section: section)
                                            Text(section.title)
                                        }
                                        .tag(section)
                                    }
                                }
                            }
                        }
                        .overlay {
                            if filteredGroups.isEmpty {
                                ContentUnavailableView.search(text: mobileSearchQuery)
                            }
                        }
                        .searchable(text: $mobileSearchQuery, prompt: Text("Search"))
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
                            ForEach(filteredGroups) { group in
                                Section(group.title) {
                                    ForEach(group.items) { section in
                                        NavigationLink(value: section) {
                                            HStack(spacing: 12) {
                                                OrbitSettingsIconTile(section: section)
                                                Text(section.title)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .overlay {
                            if filteredGroups.isEmpty {
                                ContentUnavailableView.search(text: mobileSearchQuery)
                            }
                        }
                        .searchable(text: $mobileSearchQuery, prompt: Text("Search"))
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

    #if os(macOS)
        private var canGoBack: Bool { historyIndex > 0 }
        private var canGoForward: Bool { historyIndex < history.count - 1 }

        private func navigate(to section: SectionID) {
            guard section != selection else { return }
            if historyIndex < history.count - 1 {
                history.removeSubrange((historyIndex + 1)...)
            }
            history.append(section)
            historyIndex = history.count - 1
            selection = section
        }

        private func goBack() {
            guard canGoBack else { return }
            historyIndex -= 1
            selection = history[historyIndex]
        }

        private func goForward() {
            guard canGoForward else { return }
            historyIndex += 1
            selection = history[historyIndex]
        }
    #endif
}

/// Shared semantic tinted icon badge used by Settings rows on macOS (`20×20`) and iOS (`28×28`).
private struct OrbitSettingsIconTile: View {
    let section: OrbitSettingsView.SectionID

    #if os(macOS)
        private let size: CGFloat = 20
        private let cornerRadius: CGFloat = 5
        private let symbolSize: CGFloat = 11
    #else
        private let size: CGFloat = 28
        private let cornerRadius: CGFloat = 7
        private let symbolSize: CGFloat = 14
    #endif

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [section.tileColor.opacity(0.9), section.tileColor],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            }
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: section.symbol)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

#if os(macOS)
    private struct OrbitSettingsSidebarRow: View {
        let section: OrbitSettingsView.SectionID
        let isSelected: Bool
        let action: () -> Void

        @State private var isHovered = false
        @State private var isPressed = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 9) {
                    OrbitSettingsIconTile(section: section)

                    Text(section.title)
                        .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.86))
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(isPressed ? 0.12 : 0.09))
                    } else if isHovered || isPressed {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(isPressed ? 0.08 : 0.045))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHovered = hovering
            }
            .onLongPressGesture(minimumDuration: 0, maximumDistance: .infinity) {
                // Handled by Button action.
            } onPressingChanged: { pressing in
                isPressed = pressing
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: isPressed)
        }
    }
#endif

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

private struct OrbitGeneralSettingsPane: View {
    let browser: BrowserStore
    let searchCatalog: BrowserSearchCatalog
    @State private var appearance = BrowserDeviceAppearanceStore.shared
    @State private var engineFailure: String?
    #if os(macOS)
        @State private var sidebarLayoutStore = AskSidebarRowLayoutStore.shared
        @State private var showsSidebarRowCustomizer = false
        @AppStorage("ohm.emptyPage.showsFavorites") private var showsFavoritesOnBlankPage = false
    #endif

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
                    Toggle("Show favorites on blank page", isOn: $showsFavoritesOnBlankPage)
                    LabeledContent {
                        HStack(spacing: 8) {
                            if let preset = sidebarLayoutStore.layout.matchingPreset {
                                Text(preset.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Custom")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !sidebarLayoutStore.layout.isDefault {
                                Button("Reset") {
                                    sidebarLayoutStore.reset()
                                }
                                .controlSize(.small)
                            }
                            Button("Customize…") {
                                showsSidebarRowCustomizer = true
                            }
                            .controlSize(.small)
                        }
                    } label: {
                        Text("Sidebar Thread Rows")
                        Text("Choose what Ask thread cards show, and where.")
                    }
                    Toggle(
                        isOn: Binding(
                            get: { sidebarLayoutStore.layout.workingShelfEnabled },
                            set: { sidebarLayoutStore.layout.workingShelfEnabled = $0 }
                        )
                    ) {
                        Text("Working section")
                        Text("Group background running threads into a collapsible Working shelf at the bottom.")
                    }
                #endif
            }
            #if os(macOS)
                .sheet(isPresented: $showsSidebarRowCustomizer) {
                    OrbitSidebarRowLayoutSheet(store: sidebarLayoutStore)
                }
            #endif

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
                            .accessibilityLabel(String(localized: "Delete Space"))
                            .help(String(localized: "Delete Space"))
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
                        .onSubmit { saveRenamedSpace(space) }
                }
                .formStyle(.grouped)
                .navigationTitle("Rename Space")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { renamingSpace = nil }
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

    private func saveRenamedSpace(_ space: SpaceModel) {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        browser.updateSpaceIdentity(
            space.id,
            name: trimmed,
            symbol: space.settings.symbol,
            accent: space.settings.accent
        )
        renamingSpace = nil
    }
}

// MARK: - Extensions (macOS)

#if os(macOS)
    private struct OrbitExtensionsSettingsPane: View {
        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController

        var body: some View {
            BrowserEngineExtensionSettingsPane(browser: browser, spaceAccess: spaceAccess, spaceID: nil)
        }
    }
#endif

// MARK: - AI & Memory

private struct OrbitAIMemorySettingsPane: View {
    // MARK: - Variables

    let browser: BrowserStore
    let ohm: OhmIntelligenceHost?

    @State private var memoryQuery = ""
    @State private var memoryNotes: [BrowserMemoryBlockRow] = []
    #if os(iOS)
        @AppStorage("ohm.ask.attachesPage") private var attachesPageByDefault = true
        @AppStorage("ohm.ask.defaultMac") private var defaultMacIDRaw = ""
    #endif

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let ask = ohm?.intelligence?.ask {
                        OrbitProviderSettingsPane(ask: ask, deviceLink: ohm?.intelligence?.deviceLink)
                        permissionsSection(ask)
                        OrbitCommandLineSettings(failure: ohm?.commandLineFailure)
                    } else {
                        OrbitSettingsCard {
                            OrbitSettingsRow(spacing: 10, verticalPadding: 14) {
                                ProgressView().controlSize(.small)
                                Text("Starting Ohm intelligence…")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                        }
                    }

                    if let memory = ohm?.intelligence?.memory {
                        memorySections(memory)
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .task {
                await loadMemory()
            }
        #else
            Form {
                if let deviceLink = ohm?.intelligence?.deviceLink {
                    mobileAskSection(deviceLink)
                } else {
                    Section("Ask") {
                        ProgressView("Starting Ohm intelligence…")
                    }
                }

                if let memory = ohm?.intelligence?.memory {
                    memorySections(memory)
                }
            }
            .formStyle(.grouped)
            .task {
                await loadMemory()
            }
        #endif
    }

    // MARK: - Actions - Data

    private func loadMemory() async {
        guard let intel = ohm?.activate() else { return }
        intel.memory.access = BrowserMemoryAccess(
            spaceID: browser.selectedSpaceID,
            isPrivate: browser.isPrivateBrowsing
        )
        await intel.memory.refresh()
        memoryNotes = await intel.memory.blocks(matching: memoryQuery)
    }

    // MARK: - Actions - Sections

    #if os(macOS)
        @ViewBuilder
        private func permissionsSection(_ ask: AskSessionStore) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                Text("Permissions")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)

                OrbitSettingsCard {
                    VStack(spacing: 0) {
                        OrbitSettingsRow(verticalPadding: 11) {
                            Text("Agents May").font(.system(size: 13, weight: .medium))
                            Spacer(minLength: 12)
                            Picker("", selection: Binding(get: { ask.trust.dial }, set: { ask.trust.dial = $0 })) {
                                ForEach(TrustDialMode.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220, alignment: .trailing)
                        }

                        OrbitSettingsDivider()

                        OrbitSettingsRow(verticalPadding: 11) {
                            Text("Edit files and run commands in project folder")
                                .font(.system(size: 13, weight: .medium))
                            Spacer(minLength: 12)
                            Toggle("", isOn: Binding(get: { ask.grantsFullAccess }, set: { ask.grantsFullAccess = $0 }))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }

                        ForEach(ask.trust.trustedSites, id: \.self) { site in
                            OrbitSettingsDivider()
                            OrbitSettingsRow {
                                Text(site).font(.system(size: 13))
                                Spacer(minLength: 12)
                                Button("Remove", systemImage: "minus.circle") { ask.trust.distrust(site) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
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
        #if os(macOS)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Memory Vault")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if let vaultURL = memory.summary?.vaultURL {
                        Button {
                            OrbitSettingsPlatform.revealInFinder(vaultURL)
                        } label: {
                            Label("Reveal in Finder", systemImage: "folder")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }

                OrbitSettingsCard {
                    VStack(spacing: 0) {
                        if let summary = memory.summary {
                            OrbitSettingsRow(verticalPadding: 11) {
                                Text("Notes").font(.system(size: 13, weight: .medium))
                                Spacer()
                                Text("\(summary.sharedNotes) shared · \(summary.spaceNotes) in space")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            OrbitSettingsDivider()
                        }

                        TextField("Filter memory notes…", text: $memoryQuery)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .onChange(of: memoryQuery) { _, query in
                                Task { memoryNotes = await memory.blocks(matching: query) }
                            }

                        if memoryNotes.isEmpty {
                            OrbitSettingsDivider()
                            OrbitSettingsRow(spacing: 0, verticalPadding: 11) {
                                Text("No saved memory notes").font(.system(size: 12.5)).foregroundStyle(.secondary)
                                Spacer()
                            }
                        } else {
                            ForEach(memoryNotes.prefix(30)) { note in
                                OrbitSettingsDivider()
                                OrbitSettingsRow(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(note.title).font(.system(size: 13, weight: .medium))
                                        Text(note.excerpt).font(.system(size: 12)).foregroundStyle(.secondary)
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
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        #else
            Section("Memory Vault") {
                if let summary = memory.summary {
                    LabeledContent("Shared Notes", value: "\(summary.sharedNotes)")
                    LabeledContent("Space Notes", value: "\(summary.spaceNotes)")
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
        #endif
    }
}

#if os(macOS)
    /// Native rounded surface card shared across Settings panes.
    struct OrbitSettingsCard<Content: View>: View {
        @ViewBuilder let content: () -> Content

        var body: some View {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(OrbitSettingsPlatform.controlBackgroundColor)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(OrbitSettingsPlatform.separatorColor.opacity(0.55), lineWidth: 0.5)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    struct OrbitSettingsRow<Content: View>: View {
        var alignment: VerticalAlignment = .center
        var spacing: CGFloat = 12
        var verticalPadding: CGFloat = 10
        @ViewBuilder let content: () -> Content

        var body: some View {
            HStack(alignment: alignment, spacing: spacing, content: content)
                .padding(.horizontal, 16)
                .padding(.vertical, verticalPadding)
        }
    }

    struct OrbitSettingsDivider: View {
        var opacity: Double = 0.5

        var body: some View {
            Divider().opacity(opacity)
        }
    }

    struct OrbitSettingsResetButton: View {
        let help: LocalizedStringKey
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(help)
        }
    }
#endif

// MARK: - Command Line (macOS)

#if os(macOS)
    /// The `ohm` command line tool: whether it reaches Ohm, the skill that
    /// teaches coding agents to use it, and whether agents may use other apps.
    private struct OrbitCommandLineSettings: View {
        // MARK: - Variables

        /// Why the running Ohm can't listen for the tool, if it can't.
        let failure: String?

        @AppStorage(OhmMacExternalAgentHost.enabledKey) private var isEnabled = true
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
            VStack(alignment: .leading, spacing: 10) {
                Text("Command Line")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)

                OrbitSettingsCard {
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Use Ohm from the Command Line")
                                    .font(.system(size: 13, weight: .medium))
                                Text(verbatim: linkSummary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                if let failure = failure ?? linkFailure {
                                    Text(verbatim: failure)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.red)
                                }
                            }
                            Spacer(minLength: 12)
                            Toggle("", isOn: Binding(get: { isEnabled }, set: setEnabled))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(isIsolated)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        ForEach(skills ?? []) { skill in
                            Divider().opacity(0.5)
                            HStack(spacing: 12) {
                                Text("\(skill.agentName) Skill")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer(minLength: 12)
                                Text(title(of: skill.state))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .help(skill.destinationPath)
                        }

                        Divider().opacity(0.5)

                        HStack(spacing: 12) {
                            if let skillFailure {
                                Text(verbatim: skillFailure)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.red)
                            } else {
                                Text("Agent Skills")
                                    .font(.system(size: 13, weight: .medium))
                            }
                            Spacer(minLength: 12)
                            if isUpdatingSkills || skills == nil { ProgressView().controlSize(.small) }
                            Button("Install / Refresh Skills") { Task { await installSkills() } }
                                .controlSize(.small)
                                .disabled(isIsolated || isUpdatingSkills || skills == nil)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)

                        Divider().opacity(0.5)

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Allow Desktop Computer Use")
                                    .font(.system(size: 13, weight: .medium))
                                Text("See and control other apps, excluding password managers and password fields.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Toggle("", isOn: $usesComputer)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(isIsolated)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        if usesComputer {
                            Divider().opacity(0.5)
                            permissionRow("Accessibility", isAllowed: controlsApps, pane: "Privacy_Accessibility") {
                                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                            }
                            Divider().opacity(0.5)
                            permissionRow("Screen Recording", isAllowed: recordsScreen, pane: "Privacy_ScreenCapture") {
                                _ = CGRequestScreenCaptureAccess()
                            }
                        }
                    }
                }
            }
            .task {
                refresh()
                let found = await Task.detached(priority: .utility) { ExternalAgentSetup.skillsStatus() }.value
                if !isUpdatingSkills { skills = found }
            }
            // The person comes back from System Settings with the answer changed.
            .onReceive(
                NotificationCenter.default.publisher(for: OrbitSettingsPlatform.applicationDidBecomeActiveNotification)
            ) { _ in
                refresh()
            }
        }

        private func permissionRow(
            _ title: LocalizedStringKey, isAllowed: Bool, pane: String, request: @escaping () -> Void
        ) -> some View {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Spacer(minLength: 12)
                if isAllowed {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    Button("Open System Settings…") {
                        request()
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                            OrbitSettingsPlatform.openURL(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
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
                        .buttonStyle(.bordered)
                        .controlSize(.small)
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
        let submit = {
            guard let deviceLink, !isLinking, sanitizedPairingCode.count >= 6 else { return }
            let code = sanitizedPairingCode
            Task {
                if await deviceLink.link(nearby: mac.id, code: code) != nil {
                    pairingNearbyMac = nil
                }
            }
        }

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
                        .onSubmit(submit)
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
                    Button("Connect", action: submit)
                        .disabled(isLinking || sanitizedPairingCode.count < 6)
                }
            }
        }
        #if os(macOS)
            .frame(minWidth: 320, minHeight: 220)
        #endif
    }

    private func copyToClipboard(_ value: String) {
        OrbitSettingsPlatform.copyToPasteboard(value)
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
    @State private var pendingWebsiteDataRemoval: SettingsConfirmedCommit?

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
                                    guard let space = selectedSpace else { return }
                                    pendingWebsiteDataRemoval = try? browser.core.query(
                                        WebsiteDataRemoval(
                                            workspaceID: browser.family.workspaceID,
                                            spaceID: space.id,
                                            requestID: UUID()
                                        )
                                    )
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
        .confirmationDialog(
            pendingWebsiteDataRemoval?.title ?? String(localized: "Remove All Website Data?"),
            isPresented: Binding(
                get: { pendingWebsiteDataRemoval != nil },
                set: { if !$0 { pendingWebsiteDataRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let confirmation = pendingWebsiteDataRemoval {
                Button(confirmation.confirmTitle, role: confirmation.isDestructive ? .destructive : nil) {
                    pendingWebsiteDataRemoval = nil
                    guard let delete = confirmation.intent as? DeleteBrowsingData else { return }
                    Task {
                        if let list = websiteData, list.profileID == delete.profileID {
                            await list.removeAll(delete)
                        } else {
                            _ = await browser.core.deleteData(delete)
                            await websiteData?.read()
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingWebsiteDataRemoval = nil }
        } message: {
            if let confirmation = pendingWebsiteDataRemoval {
                Text(confirmation.message)
            }
        }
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
