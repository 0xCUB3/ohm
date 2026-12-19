import OhmCore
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

        #if os(macOS)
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
                case .extensions:
                    [
                        "extension", "extensions", "addon", "add-on", "plugin", "mv3", "manifest",
                        "chromium",
                    ]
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
                [
                    SidebarGroup(
                        id: "browser", title: String(localized: "Browser"),
                        items: [
                            .general, .spaces, .adBlocker, .extensions,
                        ]),
                    SidebarGroup(
                        id: "agents", title: String(localized: "Agents"),
                        items: [
                            .aiAndMemory, .devices,
                        ]),
                    SidebarGroup(
                        id: "privacy", title: String(localized: "Privacy"),
                        items: [
                            .passwords, .privacy,
                        ]),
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
        #endif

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
                        .frame(height: 38)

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
                    Rectangle().fill(Color(nsColor: .underPageBackgroundColor).opacity(0.14))
                }

                Rectangle()
                    .fill(Color(nsColor: .separatorColor).opacity(0.45))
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
                    .frame(height: 44)

                    Rectangle()
                        .fill(Color(nsColor: .separatorColor).opacity(0.4))
                        .frame(height: 0.5)

                    sectionView(for: selection)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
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
            Group {
                if horizontalSizeClass == .regular {
                    NavigationSplitView {
                        List(SectionID.allCases, selection: $splitSelection) { section in
                            HStack(spacing: 12) {
                                OrbitSettingsIconTile(section: section)
                                Text(section.title)
                            }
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
                                    HStack(spacing: 12) {
                                        OrbitSettingsIconTile(section: section)
                                        Text(section.title)
                                    }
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
    @State private var sidebarLayoutStore = AskSidebarRowLayoutStore.shared
    @State private var showsSidebarRowCustomizer = false
    @State private var engineFailure: String?
    #if os(macOS)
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
                #endif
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
            }
            .sheet(isPresented: $showsSidebarRowCustomizer) {
                OrbitSidebarRowLayoutSheet(store: sidebarLayoutStore)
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
        private enum ProviderFieldFocus: Hashable {
            case displayName
            case customPath
            case customArgs
            case homePath
            case gcpProject
            case gcpLocation
            case apiKey
        }

        private enum ProviderAuthState: String {
            case authenticated
            case configured
            case unauthenticated
            case unknown

            init(_ raw: String) {
                self = ProviderAuthState(rawValue: raw) ?? .unknown
            }
        }

        @State private var settingsScope: ProviderSettingsScope = .thisMac
        @State private var scopeRevision: UInt64 = 0
        @State private var snapshotScope: ProviderSettingsScope?
        @State private var providerSnapshot: RemoteProviderSettingsSnapshot?
        @State private var selectedProviderID: String = "codex"
        @State private var isCheckingProviders = false
        @State private var scopeNotice: String?
        @State private var credentialSaveError: String?
        @State private var displayNameDraft = ""
        @State private var customPathDraft = ""
        @State private var customArgsDraft = ""
        @State private var homePathDraft = ""
        @State private var gcpProjectDraft = ""
        @State private var gcpLocationDraft = ""
        @State private var apiKeyDraft = ""
        @State private var authCodeDraft = ""
        @State private var antigravityMethodDraft = AntigravityAuthMethod.oauthPersonal.rawValue
        @State private var codexSignInMethod = "chatgpt"
        @State private var claudeSignInMethod = "claudeai"
        @State private var authController = ProviderAuthController()
        @State private var isPreparingAuth = false
        @State private var pendingSignOutProvider: RemoteProviderStatus?
        @State private var showsCustomACPSheet = false
        @State private var customACPName = ""
        @State private var customACPBinary = ""
        @State private var customACPArgs = ""
        @FocusState private var focusedField: ProviderFieldFocus?
    #else
        @AppStorage("ohm.ask.attachesPage") private var attachesPageByDefault = true
        @AppStorage("ohm.ask.defaultMac") private var defaultMacIDRaw = ""
    #endif

    var body: some View {
        #if os(macOS)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let ask = ohm?.intelligence?.ask {
                        if let deviceLink = ohm?.intelligence?.deviceLink,
                            ProviderSettingsScope.showsScopeBar(linkedMacCount: deviceLink.pairedMacs.count)
                        {
                            machineScopeBar(ask: ask, deviceLink: deviceLink)
                        }
                        providersSection(ask)
                        permissionsSection(ask)
                        OrbitCommandLineSettings(failure: ohm?.commandLineFailure)
                    } else {
                        OrbitSettingsCard {
                            settingsRow(spacing: 10, verticalPadding: 14) {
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
                guard let intel = ohm?.activate() else { return }
                if intel.ask.providers.isEmpty {
                    await intel.ask.refreshProviders()
                }
                await loadProviderSettings(ask: intel.ask, forceRefresh: false)
                intel.memory.access = BrowserMemoryAccess(
                    spaceID: browser.selectedSpaceID,
                    isPrivate: browser.isPrivateBrowsing
                )
                await intel.memory.refresh()
                memoryNotes = await intel.memory.blocks(matching: memoryQuery)
            }
            .onDisappear {
                authController.cancel()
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
                guard let intel = ohm?.activate() else { return }
                intel.memory.access = BrowserMemoryAccess(
                    spaceID: browser.selectedSpaceID,
                    isPrivate: browser.isPrivateBrowsing
                )
                await intel.memory.refresh()
                memoryNotes = await intel.memory.blocks(matching: memoryQuery)
            }
        #endif
    }

    #if os(macOS)
        private func machineScopeBar(ask: AskSessionStore, deviceLink: DeviceLinkSessionStore) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Applying settings on")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    Menu {
                        Group {
                            Button {
                                selectScope(.thisMac, ask: ask)
                            } label: {
                                Label("This Mac", systemImage: "laptopcomputer")
                            }

                            ForEach(deviceLink.pairedMacs) { mac in
                                Button {
                                    selectScope(.linkedMac(mac.id), ask: ask)
                                } label: {
                                    Label(
                                        mac.isReachable ? mac.name : "\(mac.name) (Offline)",
                                        systemImage: mac.symbol
                                    )
                                }
                            }

                            Divider()

                            Button {
                                selectScope(.allMacs, ask: ask)
                            } label: {
                                Label("All Macs", systemImage: "laptopcomputer.and.ipad")
                            }
                        }
                        .labelStyle(.titleAndIcon)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: scopeSymbol(deviceLink: deviceLink))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(scopeTitle(deviceLink: deviceLink))
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Spacer(minLength: 0)
                }

                if let scopeNotice {
                    Text(scopeNotice)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: deviceLink.pairedMacs.map(\.id)) { _, ids in
                if case .linkedMac(let id) = settingsScope, !ids.contains(id) {
                    selectScope(.thisMac, ask: ask)
                } else if ids.isEmpty && settingsScope != .thisMac {
                    selectScope(.thisMac, ask: ask)
                }
            }
        }

        private func scopeTitle(deviceLink: DeviceLinkSessionStore) -> String {
            switch settingsScope {
            case .thisMac:
                return String(localized: "This Mac")
            case .linkedMac(let id):
                return deviceLink.pairedMacs.first(where: { $0.id == id })?.name ?? String(localized: "Linked Mac")
            case .allMacs:
                return String(localized: "All Macs")
            }
        }

        private func scopeSymbol(deviceLink: DeviceLinkSessionStore) -> String {
            switch settingsScope {
            case .thisMac:
                return "laptopcomputer"
            case .linkedMac(let id):
                return deviceLink.pairedMacs.first(where: { $0.id == id })?.symbol ?? "desktopcomputer"
            case .allMacs:
                return "laptopcomputer.and.ipad"
            }
        }

        private func selectScope(_ next: ProviderSettingsScope, ask: AskSessionStore) {
            guard settingsScope != next else { return }
            settingsScope = next
            scopeRevision &+= 1
            snapshotScope = nil
            providerSnapshot = nil
            scopeNotice = nil
            focusedField = nil
            clearProviderDrafts()
            authController.cancel()
            isCheckingProviders = true
            let revision = scopeRevision
            Task { await loadProviderSettings(scope: next, revision: revision, ask: ask, forceRefresh: false) }
        }

        private func clearProviderDrafts() {
            displayNameDraft = ""
            customPathDraft = ""
            customArgsDraft = ""
            homePathDraft = ""
            gcpProjectDraft = ""
            gcpLocationDraft = ""
            apiKeyDraft = ""
            authCodeDraft = ""
        }

        @ViewBuilder
        private func providersSection(_ ask: AskSessionStore) -> some View {
            let providers = providerSnapshot?.providers ?? []
            let catalog = providerSnapshot?.catalog ?? LocalProviderSettingsService.catalogEntries
            let selected = providers.first(where: { $0.id == selectedProviderID }) ?? providers.first

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Text("Providers")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)

                    Menu {
                        addProviderMenuItems(catalog: catalog, ask: ask)
                            .labelStyle(.titleAndIcon)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Add provider")

                    Spacer()

                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Button {
                            Task { await loadProviderSettings(ask: ask, forceRefresh: true) }
                        } label: {
                            HStack(spacing: 5) {
                                if isCheckingProviders {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                Text(checkedCaption(now: context.date))
                                    .font(.system(size: 12))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(isCheckingProviders)
                    }
                }

                OrbitSettingsCard {
                    if providers.isEmpty {
                        VStack(spacing: 0) {
                            settingsRow(spacing: 10, verticalPadding: 14) {
                                if isCheckingProviders {
                                    ProgressView().controlSize(.small)
                                    Text("Checking providers…")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(scopeNotice ?? String(localized: "No local providers detected."))
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            settingsDivider()
                            addProviderRow(catalog: catalog, ask: ask)
                        }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                                    if index > 0 { settingsDivider(0.45) }
                                    providerRow(provider, isSelected: selected?.id == provider.id, ask: ask)
                                }
                                Spacer(minLength: 0)
                                settingsDivider()
                                addProviderRow(catalog: catalog, ask: ask)
                            }
                            .frame(width: 224)
                            .frame(maxHeight: .infinity, alignment: .top)

                            if let selected {
                                providerDetailCard(selected, ask: ask)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                    .overlay(alignment: .leading) {
                                        Rectangle()
                                            .fill(Color(nsColor: .separatorColor).opacity(0.55))
                                            .frame(width: 0.5)
                                    }
                            }
                        }
                    }
                }
            }
            .sheet(isPresented: $showsCustomACPSheet) {
                customACPProviderSheet(ask: ask)
            }
            .confirmationDialog(
                "Sign out of \(pendingSignOutProvider?.title ?? "")?",
                isPresented: Binding(
                    get: { pendingSignOutProvider != nil },
                    set: { if !$0 { pendingSignOutProvider = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let provider = pendingSignOutProvider {
                    Button("Sign out", role: .destructive) {
                        pendingSignOutProvider = nil
                        performSignOut(for: provider, ask: ask)
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingSignOutProvider = nil
                }
            } message: {
                if let provider = pendingSignOutProvider {
                    Text(
                        "Sign out of \(provider.title)? This signs out of the \(provider.title) CLI everywhere on this Mac unless a separate config directory is set."
                    )
                }
            }
        }

        @ViewBuilder
        private func addProviderMenuItems(
            catalog: [RemoteProviderCatalogEntry],
            ask: AskSessionStore
        ) -> some View {
            Group {
                ForEach(catalog) { entry in
                    Button {
                        let requestedScope = snapshotScope ?? settingsScope
                        Task {
                            let beforeIDs = Set(providerSnapshot?.providers.map(\.id) ?? [])
                            await applyPatch(
                                RemoteProviderSettingsPatch(addProviderKindID: entry.id),
                                scope: requestedScope,
                                ask: ask
                            )
                            guard settingsScope == requestedScope else { return }
                            if let added = providerSnapshot?.providers.first(where: { !beforeIDs.contains($0.id) }) {
                                selectProvider(added)
                            } else if let existing = providerSnapshot?.providers.first(where: { $0.id == entry.id }) {
                                selectProvider(existing)
                            }
                        }
                    } label: {
                        Label(entry.title, systemImage: entry.symbol)
                    }
                }

                Divider()

                Button {
                    customACPName = ""
                    customACPBinary = ""
                    customACPArgs = ""
                    showsCustomACPSheet = true
                } label: {
                    Label("Custom ACP…", systemImage: "terminal")
                }
            }
            .labelStyle(.titleAndIcon)
        }

        private func settingsDivider(_ opacity: Double = 0.5) -> some View {
            Divider().opacity(opacity)
        }

        private func settingsRow<Content: View>(
            alignment: VerticalAlignment = .center,
            spacing: CGFloat = 12,
            verticalPadding: CGFloat = 10,
            @ViewBuilder content: () -> Content
        ) -> some View {
            HStack(alignment: alignment, spacing: spacing, content: content)
                .padding(.horizontal, 16)
                .padding(.vertical, verticalPadding)
        }

        private func resetIconButton(help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(help)
        }

        private func addProviderRow(
            catalog: [RemoteProviderCatalogEntry],
            ask: AskSessionStore
        ) -> some View {
            settingsRow(spacing: 0, verticalPadding: 11) {
                Menu {
                    addProviderMenuItems(catalog: catalog, ask: ask)
                        .labelStyle(.titleAndIcon)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, alignment: .center)
                        Text("Add provider")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer(minLength: 0)
            }
        }

        private func customACPProviderSheet(ask: AskSessionStore) -> some View {
            VStack(alignment: .leading, spacing: 14) {
                Text("Add Custom ACP Provider")
                    .font(.system(size: 14, weight: .semibold))

                Form {
                    TextField("Display name", text: $customACPName, prompt: Text("My ACP Agent"))
                    TextField("CLI binary path", text: $customACPBinary, prompt: Text("/usr/local/bin/my-agent"))
                        .font(.system(size: 12, design: .monospaced))
                    TextField("Arguments (optional)", text: $customACPArgs, prompt: Text("acp"))
                        .font(.system(size: 12, design: .monospaced))
                }
                .formStyle(.grouped)

                HStack {
                    Spacer()
                    Button("Cancel") {
                        showsCustomACPSheet = false
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("Add") {
                        let name = customACPName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let binary = customACPBinary.trimmingCharacters(in: .whitespacesAndNewlines)
                        let args = Self.parseArguments(customACPArgs)
                        showsCustomACPSheet = false
                        Task {
                            let beforeIDs = Set(providerSnapshot?.providers.map(\.id) ?? [])
                            await applyPatch(
                                RemoteProviderSettingsPatch(
                                    isEnabled: true,
                                    displayNameOverride: name.isEmpty ? nil : name,
                                    customBinaryPath: binary,
                                    customArguments: args,
                                    addProviderKindID: "custom"
                                ),
                                ask: ask
                            )
                            if let added = providerSnapshot?.providers.first(where: { !beforeIDs.contains($0.id) }) {
                                selectProvider(added)
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(customACPBinary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .frame(width: 400)
        }

        private func selectProvider(_ provider: RemoteProviderStatus) {
            selectedProviderID = provider.id
            displayNameDraft = provider.displayNameOverride ?? provider.title
            customPathDraft = provider.customBinaryPath ?? ""
            customArgsDraft = (provider.customArguments ?? []).joined(separator: " ")
            homePathDraft = provider.homePath ?? ""
            gcpProjectDraft = provider.gcpProject ?? ""
            gcpLocationDraft = provider.gcpLocation ?? ""
            apiKeyDraft = ""
            authCodeDraft = ""
            credentialSaveError = nil
            antigravityMethodDraft =
                provider.authMethod ?? AntigravityAuthMethod.oauthPersonal.rawValue
            authController.resetIfIdle(for: provider.id)
        }

        private static func parseArguments(_ raw: String) -> [String] {
            raw.split(whereSeparator: \.isWhitespace).map(String.init)
        }

        private func providerStatusDotColor(for provider: RemoteProviderStatus) -> Color {
            if !provider.isInstalled { return OhmStatusTone.danger.color.opacity(0.85) }
            if !provider.isEnabled { return .secondary.opacity(0.55) }
            switch ProviderAuthState(provider.authStatus) {
            case .authenticated: return OhmStatusTone.success.color
            case .configured: return OhmStatusTone.warning.color
            case .unauthenticated: return OhmStatusTone.warning.color
            case .unknown: return .secondary.opacity(0.65)
            }
        }

        private func providerRow(
            _ provider: RemoteProviderStatus,
            isSelected: Bool,
            ask: AskSessionStore
        ) -> some View {
            HStack(spacing: 8) {
                OrbitProviderIcon(
                    providerID: provider.baseKindID,
                    fallbackSymbol: provider.symbol,
                    size: 16,
                    muted: !(provider.isEnabled && provider.isInstalled)
                )
                .frame(width: 18, alignment: .center)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(provider.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(
                                provider.isEnabled && provider.isInstalled ? Color.primary : Color.secondary
                            )
                            .lineLimit(1)

                        if let version = provider.version {
                            Text(version)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: 5) {
                        Circle()
                            .fill(providerStatusDotColor(for: provider))
                            .frame(width: 6, height: 6)
                        Text(provider.compactStatusLine)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Toggle(
                    "",
                    isOn: Binding(
                        get: { provider.isEnabled && provider.isInstalled },
                        set: { enabled in
                            Task {
                                await applyPatch(
                                    RemoteProviderSettingsPatch(providerID: provider.id, isEnabled: enabled),
                                    ask: ask
                                )
                            }
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!provider.isInstalled && provider.customBinaryPath == nil)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                if isSelected {
                    Rectangle().fill(Color.primary.opacity(0.065))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                selectProvider(provider)
            }
        }

        private func providerDetailCard(
            _ provider: RemoteProviderStatus,
            ask: AskSessionStore
        ) -> some View {
            let activeModel =
                provider.models.first(where: { $0.id == provider.defaultModelID })
                ?? provider.models.first(where: \.isDefault)
                ?? provider.models.first
            let hasOverrides =
                provider.displayNameOverride != nil || provider.defaultModelID != nil
                || provider.defaultEffortID != nil || (provider.customBinaryPath?.isEmpty == false)
                || (provider.customArguments?.isEmpty == false) || (provider.homePath?.isEmpty == false)
                || (provider.authMethod?.isEmpty == false && provider.baseKindID != "antigravity")
                || (provider.gcpProject?.isEmpty == false) || (provider.gcpLocation?.isEmpty == false)
                || provider.hasAPIKey
            let supportsInAppAuth =
                settingsScope == .thisMac
                && ["antigravity", "codex", "claude"].contains(provider.baseKindID)

            return VStack(alignment: .leading, spacing: 0) {
                settingsRow(spacing: 10, verticalPadding: 12) {
                    OrbitProviderIcon(providerID: provider.baseKindID, fallbackSymbol: provider.symbol, size: 16)
                        .frame(width: 20, alignment: .center)
                    Text(provider.title).font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    if let version = provider.version {
                        Text(version).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                    if hasOverrides {
                        resetIconButton(help: "Reset overrides for \(provider.title)") {
                            Task {
                                await applyPatch(
                                    RemoteProviderSettingsPatch(providerID: provider.id, resetProvider: true), ask: ask
                                )
                            }
                        }
                    }
                    if provider.isRemovable {
                        Button {
                            Task {
                                await applyPatch(
                                    RemoteProviderSettingsPatch(providerID: provider.id, removeProvider: true), ask: ask
                                )
                            }
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(provider.title)")
                    }
                }

                settingsDivider()

                settingsRow(verticalPadding: 11) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Status").font(.system(size: 13, weight: .medium))
                        HStack(spacing: 6) {
                            Circle().fill(providerStatusDotColor(for: provider)).frame(width: 6.5, height: 6.5)
                            Text(detailStatusCaption(for: provider))
                                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 12)
                    Button("Recheck") { Task { await loadProviderSettings(ask: ask, forceRefresh: true) } }
                        .controlSize(.small)
                        .disabled(isCheckingProviders)
                }

                if supportsInAppAuth {
                    settingsDivider()
                    providerAuthSection(provider, ask: ask)
                }

                settingsDivider()

                settingsRow {
                    Text("Display name").font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 12)
                    TextField(provider.title, text: $displayNameDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .frame(width: 240)
                        .focused($focusedField, equals: .displayName)
                        .onSubmit { commitFocusedField(.displayName, for: provider, ask: ask) }
                }
                .onChange(of: focusedField) { previous, next in
                    if let previous, previous != next { commitFocusedField(previous, for: provider, ask: ask) }
                }

                if !provider.models.isEmpty {
                    settingsDivider()
                    settingsRow {
                        Text("Default model").font(.system(size: 13, weight: .medium))
                        Spacer(minLength: 12)
                        Picker(
                            "",
                            selection: Binding(
                                get: { activeModel?.id ?? "" },
                                set: { nextID in
                                    let chosen = provider.models.first(where: { $0.id == nextID })
                                    Task {
                                        await applyPatch(
                                            RemoteProviderSettingsPatch(
                                                providerID: provider.id,
                                                defaultModelID: nextID,
                                                defaultEffortID: chosen?.defaultEffortID
                                            ),
                                            ask: ask
                                        )
                                    }
                                }
                            )
                        ) {
                            ForEach(provider.models) { model in Text(model.title).tag(model.id) }
                        }
                        .labelsHidden()
                        .frame(width: 240, alignment: .trailing)
                    }
                }

                if let activeModel, activeModel.efforts.count > 1 {
                    settingsDivider()
                    settingsRow {
                        Text("Effort").font(.system(size: 13, weight: .medium))
                        Spacer(minLength: 12)
                        Picker(
                            "",
                            selection: Binding(
                                get: { provider.defaultEffortID ?? activeModel.defaultEffortID ?? "" },
                                set: { nextEffort in
                                    Task {
                                        await applyPatch(
                                            RemoteProviderSettingsPatch(
                                                providerID: provider.id, defaultEffortID: nextEffort
                                            ),
                                            ask: ask
                                        )
                                    }
                                }
                            )
                        ) {
                            ForEach(activeModel.efforts) { effort in Text(effort.title).tag(effort.id) }
                        }
                        .labelsHidden()
                        .frame(width: 180, alignment: .trailing)
                    }
                }

                if provider.baseKindID == "codex" || provider.baseKindID == "claude" {
                    settingsDivider()
                    settingsRow(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Config directory").font(.system(size: 13, weight: .medium))
                            Text(provider.baseKindID == "codex" ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR")
                                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 12)
                        if !homePathDraft.isEmpty || provider.homePath != nil {
                            resetIconButton(help: "Use default config directory") {
                                homePathDraft = ""
                                Task {
                                    await applyPatch(
                                        RemoteProviderSettingsPatch(providerID: provider.id, homePath: ""), ask: ask
                                    )
                                }
                            }
                        }
                        TextField(provider.baseKindID == "codex" ? "~/.codex" : "~/.claude", text: $homePathDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 240)
                            .focused($focusedField, equals: .homePath)
                            .help(HarnessDiscovery.expandTildePath(homePathDraft) ?? "")
                            .onSubmit { commitFocusedField(.homePath, for: provider, ask: ask) }
                    }
                }

                settingsDivider()

                settingsRow(spacing: 8) {
                    Text("CLI path").font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 12)
                    if !customPathDraft.isEmpty || provider.customBinaryPath != nil {
                        resetIconButton(help: "Use auto-detected CLI path") {
                            customPathDraft = ""
                            Task {
                                await applyPatch(
                                    RemoteProviderSettingsPatch(providerID: provider.id, customBinaryPath: ""), ask: ask
                                )
                            }
                        }
                    }
                    TextField(provider.detectedBinaryPath ?? "Auto-detected from PATH", text: $customPathDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 240)
                        .focused($focusedField, equals: .customPath)
                        .help(HarnessDiscovery.expandTildePath(customPathDraft) ?? provider.detectedBinaryPath ?? "")
                        .onSubmit { commitFocusedField(.customPath, for: provider, ask: ask) }
                }

                if provider.supportsCustomArguments {
                    settingsDivider()
                    settingsRow {
                        Text("Arguments").font(.system(size: 13, weight: .medium))
                        Spacer(minLength: 12)
                        TextField(
                            provider.defaultArguments.isEmpty
                                ? "None" : provider.defaultArguments.joined(separator: " "),
                            text: $customArgsDraft
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 240)
                        .focused($focusedField, equals: .customArgs)
                        .onSubmit { commitFocusedField(.customArgs, for: provider, ask: ask) }
                    }
                }
            }
        }

        @ViewBuilder
        private func providerAuthSection(
            _ provider: RemoteProviderStatus,
            ask: AskSessionStore
        ) -> some View {
            let isActiveHere = authController.activeProviderID == provider.id
            let isBusyHere = isActiveHere && authController.isBusy
            let isAnyAuthBusy = authController.isBusy || isPreparingAuth
            let authState = ProviderAuthState(provider.authStatus)
            let isSignedIn = authState == .authenticated
            let isConfigured = authState == .configured
            let hasCredential = isSignedIn || isConfigured
            let agyMethod =
                AntigravityAuthMethod(rawValue: antigravityMethodDraft) ?? .oauthPersonal

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("Account")
                        .font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 12)

                    if provider.baseKindID == "antigravity" {
                        Picker(
                            "",
                            selection: Binding(
                                get: { antigravityMethodDraft },
                                set: { next in
                                    antigravityMethodDraft = next
                                    Task {
                                        await applyPatch(
                                            RemoteProviderSettingsPatch(providerID: provider.id, authMethod: next),
                                            ask: ask
                                        )
                                    }
                                }
                            )
                        ) {
                            ForEach(AntigravityAuthMethod.allCases) { method in
                                Label(method.title, systemImage: method.symbol).tag(method.rawValue)
                            }
                            .labelStyle(.titleAndIcon)
                        }
                        .labelsHidden()
                        .frame(width: 220, alignment: .trailing)
                        .disabled(isAnyAuthBusy)
                    } else if provider.baseKindID == "codex" {
                        Picker("", selection: $codexSignInMethod) {
                            Label("ChatGPT", systemImage: "person.crop.circle").tag("chatgpt")
                            Label("API key", systemImage: "key").tag("apiKey")
                        }
                        .labelsHidden()
                        .frame(width: 150, alignment: .trailing)
                        .disabled(isAnyAuthBusy)
                    } else if provider.baseKindID == "claude" {
                        Picker("", selection: $claudeSignInMethod) {
                            Label("Claude.ai", systemImage: "person.crop.circle").tag("claudeai")
                            Label("Console", systemImage: "key").tag("console")
                            Label("SSO", systemImage: "building.2").tag("sso")
                        }
                        .labelsHidden()
                        .frame(width: 150, alignment: .trailing)
                        .disabled(isAnyAuthBusy)
                    }
                }

                // Antigravity conditional API key / GCP rows
                if provider.baseKindID == "antigravity" && agyMethod.supportsAPIKey {
                    HStack(spacing: 8) {
                        Text("API key")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        if provider.hasAPIKey && apiKeyDraft.isEmpty {
                            Button("Clear") {
                                Task {
                                    await applyPatch(
                                        RemoteProviderSettingsPatch(providerID: provider.id, apiKey: ""),
                                        ask: ask
                                    )
                                }
                            }
                            .controlSize(.small)
                            .disabled(isAnyAuthBusy)
                        }
                        SecureField(
                            provider.hasAPIKey ? "Saved" : "Enter API key",
                            text: $apiKeyDraft
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 220)
                        .focused($focusedField, equals: .apiKey)
                        .onSubmit {
                            commitAPIKey(for: provider, ask: ask)
                        }
                        if !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("Save") {
                                commitAPIKey(for: provider, ask: ask)
                            }
                            .controlSize(.small)
                            .disabled(isAnyAuthBusy)
                        }
                    }
                }

                if provider.baseKindID == "antigravity" && agyMethod.supportsGCP {
                    HStack(spacing: 8) {
                        Text("GCP project")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        TextField("my-gcp-project", text: $gcpProjectDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 220)
                            .focused($focusedField, equals: .gcpProject)
                            .onSubmit { commitFocusedField(.gcpProject, for: provider, ask: ask) }
                    }

                    HStack(spacing: 8) {
                        Text("GCP location")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        TextField("us-central1", text: $gcpLocationDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 220)
                            .focused($focusedField, equals: .gcpLocation)
                            .onSubmit { commitFocusedField(.gcpLocation, for: provider, ask: ask) }
                    }
                }

                // Action buttons row
                HStack(spacing: 8) {
                    if isBusyHere {
                        ProgressView().controlSize(.small)
                        if let status = authController.statusMessage {
                            Text(status)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        if let url = authController.authorizationURL {
                            Button("Open browser") {
                                authController.openAuthorizationURL()
                            }
                            .controlSize(.small)

                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Copy sign-in link")
                        }
                        Button("Cancel") {
                            authController.cancel()
                        }
                        .controlSize(.small)
                    } else {
                        let primaryTitle: String = {
                            if provider.baseKindID == "antigravity" && !agyMethod.usesBrowser {
                                return hasCredential ? String(localized: "Reconnect") : String(localized: "Connect")
                            }
                            return isSignedIn ? String(localized: "Change account") : String(localized: "Sign in")
                        }()

                        Button(primaryTitle) {
                            startSignIn(for: provider, ask: ask)
                        }
                        .controlSize(.small)
                        .disabled(!provider.isInstalled || !provider.isEnabled || isAnyAuthBusy)

                        if hasCredential {
                            let isAntigravityAPIKey =
                                provider.baseKindID == "antigravity" && agyMethod.supportsAPIKey && provider.hasAPIKey
                            Button(isAntigravityAPIKey ? "Remove key" : "Sign out") {
                                requestSignOut(for: provider, ask: ask)
                            }
                            .controlSize(.small)
                            .disabled(isAnyAuthBusy)
                        }

                        Spacer(minLength: 0)
                    }
                }

                // Inline code / API key prompt during active sign-in
                if isBusyHere && authController.acceptsInput {
                    HStack(spacing: 8) {
                        if authController.inputKind == .apiKey {
                            SecureField(
                                authController.inputPrompt ?? "API key",
                                text: $authCodeDraft
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .onSubmit {
                                submitAuthInput()
                            }
                        } else {
                            TextField(
                                authController.inputPrompt ?? "Paste code",
                                text: $authCodeDraft
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .onSubmit {
                                submitAuthInput()
                            }
                        }

                        Button("Connect") {
                            submitAuthInput()
                        }
                        .controlSize(.small)
                        .disabled(authCodeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                // Inline success / error feedback banner
                if let saveError = credentialSaveError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(OhmStatusTone.danger.color)
                        Text(saveError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(OhmStatusTone.danger.color)
                    }
                } else if isActiveHere, let error = authController.errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(OhmStatusTone.danger.color)
                        Text(error)
                            .font(.system(size: 11.5))
                            .foregroundStyle(OhmStatusTone.danger.color)
                    }
                } else if isActiveHere, !isBusyHere, authController.phase == .succeeded,
                    let msg = authController.statusMessage
                {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(OhmStatusTone.success.color)
                        Text(msg)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }

        private func selectedAuthMethod(for provider: RemoteProviderStatus) -> String {
            switch provider.baseKindID {
            case "antigravity": return antigravityMethodDraft
            case "codex": return codexSignInMethod
            case "claude": return claudeSignInMethod
            default: return ""
            }
        }

        private func requestSignOut(for provider: RemoteProviderStatus, ask: AskSessionStore) {
            guard !isPreparingAuth && !authController.isBusy else { return }
            let isSharedCLI =
                (provider.baseKindID == "codex" || provider.baseKindID == "claude")
                && HarnessDiscovery.expandTildePath(provider.homePath) == nil
            if isSharedCLI {
                pendingSignOutProvider = provider
            } else {
                performSignOut(for: provider, ask: ask)
            }
        }

        private func performSignOut(for provider: RemoteProviderStatus, ask: AskSessionStore) {
            guard !isPreparingAuth && !authController.isBusy else { return }
            let method = selectedAuthMethod(for: provider)
            if provider.baseKindID == "antigravity",
                let agyMethod = AntigravityAuthMethod(rawValue: method),
                agyMethod.supportsAPIKey
            {
                isPreparingAuth = true
                credentialSaveError = nil
                Task {
                    defer { isPreparingAuth = false }
                    let saved = await applyPatch(
                        RemoteProviderSettingsPatch(providerID: provider.id, apiKey: ""),
                        ask: ask
                    )
                    if saved {
                        apiKeyDraft = ""
                        await ask.refreshProviders()
                    } else {
                        credentialSaveError =
                            scopeNotice ?? String(localized: "Could not remove credentials. Try again.")
                    }
                }
                return
            }

            let executablePath =
                HarnessDiscovery.expandTildePath(provider.customBinaryPath) ?? provider.detectedBinaryPath
            let homePath = HarnessDiscovery.expandTildePath(provider.homePath)
            authController.signOut(
                providerID: provider.id,
                baseKindID: provider.baseKindID,
                executablePath: executablePath,
                method: method,
                homePath: homePath
            ) {
                await loadProviderSettings(ask: ask, forceRefresh: true)
                await ask.refreshProviders()
            }
        }

        private func startSignIn(for provider: RemoteProviderStatus, ask: AskSessionStore) {
            guard !isPreparingAuth && !authController.isBusy else { return }
            guard
                let executablePath =
                    HarnessDiscovery.expandTildePath(provider.customBinaryPath) ?? provider.detectedBinaryPath
            else { return }
            isPreparingAuth = true
            authCodeDraft = ""
            credentialSaveError = nil
            let method = selectedAuthMethod(for: provider)
            let pendingAPIKey = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let pendingProject = gcpProjectDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let pendingLocation = gcpLocationDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasSavedAPIKey = provider.baseKindID == "antigravity" && provider.hasAPIKey

            Task {
                defer { isPreparingAuth = false }
                if provider.baseKindID == "antigravity" {
                    var patch = RemoteProviderSettingsPatch(providerID: provider.id, authMethod: method)
                    if !pendingAPIKey.isEmpty { patch.apiKey = pendingAPIKey }
                    if !pendingProject.isEmpty { patch.gcpProject = pendingProject }
                    if !pendingLocation.isEmpty { patch.gcpLocation = pendingLocation }
                    let saved = await applyPatch(patch, ask: ask)
                    guard saved else {
                        credentialSaveError =
                            scopeNotice ?? String(localized: "Could not save credentials. Try again.")
                        return
                    }
                    if !pendingAPIKey.isEmpty {
                        apiKeyDraft = ""
                    }
                }

                let request = ProviderAuthController.SignInRequest(
                    providerID: provider.id,
                    baseKindID: provider.baseKindID,
                    executablePath: executablePath,
                    method: method,
                    homePath: HarnessDiscovery.expandTildePath(provider.homePath),
                    gcpProject: pendingProject.isEmpty ? provider.gcpProject : pendingProject,
                    gcpLocation: pendingLocation.isEmpty ? provider.gcpLocation : pendingLocation,
                    apiKey: pendingAPIKey.isEmpty ? nil : pendingAPIKey,
                    hasSavedAPIKey: hasSavedAPIKey
                )
                authController.startSignIn(request) {
                    await loadProviderSettings(ask: ask, forceRefresh: true)
                    await ask.refreshProviders()
                }
            }
        }

        private func submitAuthInput() {
            let value = authCodeDraft
            authCodeDraft = ""
            authController.submitInput(value)
        }

        private func detailStatusCaption(for provider: RemoteProviderStatus) -> String {
            if !provider.isInstalled {
                if let hint = provider.signInHint {
                    return "Not installed · \(hint)"
                }
                return "Not installed"
            }
            if !provider.isEnabled {
                return "Disabled"
            }
            switch ProviderAuthState(provider.authStatus) {
            case .authenticated:
                if let detail = provider.authDetail, !detail.isEmpty {
                    return "Authenticated · \(detail)"
                }
                return "Authenticated"
            case .configured:
                if let detail = provider.authDetail, !detail.isEmpty {
                    return "Configured · \(detail)"
                }
                return "Configured"
            case .unauthenticated:
                if let hint = provider.signInHint {
                    return "Not signed in · \(hint)"
                }
                return "Not signed in"
            case .unknown:
                if provider.baseKindID == "antigravity" {
                    return "Installed · Sign-in not checked"
                }
                return "Installed"
            }
        }

        private func checkedCaption(now: Date) -> String {
            if isCheckingProviders { return String(localized: "Checking…") }
            guard let checkedAt = providerSnapshot?.checkedAt else {
                return String(localized: "Refresh")
            }
            let seconds = max(0, Int(now.timeIntervalSince(checkedAt)))
            if seconds < 60 { return String(localized: "Checked just now") }
            let minutes = seconds / 60
            if minutes < 60 { return String(localized: "Checked \(minutes)m ago") }
            return String(localized: "Checked \(minutes / 60)h ago")
        }

        private func commitFocusedField(
            _ field: ProviderFieldFocus, for provider: RemoteProviderStatus, ask: AskSessionStore
        ) {
            guard let activeScope = snapshotScope,
                activeScope == settingsScope,
                providerSnapshot?.providers.contains(where: { $0.id == provider.id }) == true
            else { return }
            var patch: RemoteProviderSettingsPatch?
            switch field {
            case .displayName:
                let trimmed = displayNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed != (provider.displayNameOverride ?? provider.title) else { return }
                let next = (trimmed.isEmpty || trimmed == provider.title) ? "" : trimmed
                patch = RemoteProviderSettingsPatch(providerID: provider.id, displayNameOverride: next)
            case .customPath:
                let trimmed = customPathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed != (provider.customBinaryPath ?? "") else { return }
                patch = RemoteProviderSettingsPatch(providerID: provider.id, customBinaryPath: trimmed)
            case .customArgs:
                let parsed = Self.parseArguments(customArgsDraft)
                guard parsed != (provider.customArguments ?? []) else { return }
                patch = RemoteProviderSettingsPatch(providerID: provider.id, customArguments: parsed)
            case .homePath:
                let trimmed = homePathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed != (provider.homePath ?? "") else { return }
                patch = RemoteProviderSettingsPatch(providerID: provider.id, homePath: trimmed)
            case .gcpProject:
                let trimmed = gcpProjectDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed != (provider.gcpProject ?? "") else { return }
                patch = RemoteProviderSettingsPatch(providerID: provider.id, gcpProject: trimmed)
            case .gcpLocation:
                let trimmed = gcpLocationDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed != (provider.gcpLocation ?? "") else { return }
                patch = RemoteProviderSettingsPatch(providerID: provider.id, gcpLocation: trimmed)
            case .apiKey:
                return
            }
            if let patch { Task { await applyPatch(patch, scope: activeScope, ask: ask) } }
        }

        private func commitAPIKey(for provider: RemoteProviderStatus, ask: AskSessionStore) {
            guard let activeScope = snapshotScope,
                activeScope == settingsScope,
                providerSnapshot?.providers.contains(where: { $0.id == provider.id }) == true
            else { return }
            let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            credentialSaveError = nil
            Task {
                let saved = await applyPatch(
                    RemoteProviderSettingsPatch(providerID: provider.id, apiKey: trimmed),
                    scope: activeScope,
                    ask: ask
                )
                if saved {
                    if apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
                        apiKeyDraft = ""
                    }
                    await ask.refreshProviders()
                } else {
                    credentialSaveError =
                        scopeNotice ?? String(localized: "Could not save API key. Try again.")
                }
            }
        }

        private func loadProviderSettings(
            scope: ProviderSettingsScope? = nil,
            revision: UInt64? = nil,
            ask: AskSessionStore,
            forceRefresh: Bool
        ) async {
            let requestedScope = scope ?? settingsScope
            let requestRevision: UInt64
            if let revision {
                requestRevision = revision
            } else {
                scopeRevision &+= 1
                requestRevision = scopeRevision
            }
            isCheckingProviders = true
            let result = await ask.fetchProviderSettings(scope: requestedScope, forceRefresh: forceRefresh)
            guard settingsScope == requestedScope, scopeRevision == requestRevision else { return }
            isCheckingProviders = false
            snapshotScope = requestedScope
            providerSnapshot = result.snapshot
            scopeNotice = result.warning
            if let snapshot = result.snapshot {
                if !snapshot.providers.contains(where: { $0.id == selectedProviderID }) {
                    if let first = snapshot.providers.first(where: \.isInstalled) ?? snapshot.providers.first {
                        selectProvider(first)
                    }
                } else if let active = snapshot.providers.first(where: { $0.id == selectedProviderID }) {
                    selectProvider(active)
                }
            }
        }

        @discardableResult
        private func applyPatch(
            _ patch: RemoteProviderSettingsPatch,
            scope: ProviderSettingsScope? = nil,
            ask: AskSessionStore
        ) async -> Bool {
            let requestedScope = scope ?? snapshotScope ?? settingsScope
            guard requestedScope == settingsScope else { return false }
            scopeRevision &+= 1
            let requestRevision = scopeRevision
            isCheckingProviders = true
            let outcome = await ask.applyProviderSettings(patch, scope: requestedScope)
            guard settingsScope == requestedScope, scopeRevision == requestRevision else { return false }
            isCheckingProviders = false
            if let snapshot = outcome.primarySnapshot {
                snapshotScope = requestedScope
                providerSnapshot = snapshot
                if let active = snapshot.providers.first(where: { $0.id == selectedProviderID }) {
                    selectProvider(active)
                } else if let first = snapshot.providers.first {
                    selectProvider(first)
                }
                scopeNotice = outcome.warningMessage
                return true
            }
            scopeNotice = outcome.warningMessage ?? String(localized: "Could not save provider settings.")
            return false
        }

        @ViewBuilder
        private func permissionsSection(_ ask: AskSessionStore) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                Text("Permissions")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)

                OrbitSettingsCard {
                    VStack(spacing: 0) {
                        settingsRow(verticalPadding: 11) {
                            Text("Agents May").font(.system(size: 13, weight: .medium))
                            Spacer(minLength: 12)
                            Picker(
                                "",
                                selection: Binding(get: { ask.trust.dial }, set: { ask.trust.dial = $0 })
                            ) {
                                ForEach(TrustDialMode.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220, alignment: .trailing)
                        }

                        settingsDivider()

                        settingsRow(verticalPadding: 11) {
                            Text("Edit files and run commands in project folder")
                                .font(.system(size: 13, weight: .medium))
                            Spacer(minLength: 12)
                            Toggle(
                                "",
                                isOn: Binding(get: { ask.grantsFullAccess }, set: { ask.grantsFullAccess = $0 })
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }

                        ForEach(ask.trust.trustedSites, id: \.self) { site in
                            settingsDivider()
                            settingsRow {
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
                            NSWorkspace.shared.activateFileViewerSelecting([vaultURL])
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
                            settingsRow(verticalPadding: 11) {
                                Text("Notes").font(.system(size: 13, weight: .medium))
                                Spacer()
                                Text("\(summary.sharedNotes) shared · \(summary.spaceNotes) in space")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            settingsDivider()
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
                            settingsDivider()
                            settingsRow(spacing: 0, verticalPadding: 11) {
                                Text("No saved memory notes").font(.system(size: 12.5)).foregroundStyle(.secondary)
                                Spacer()
                            }
                        } else {
                            ForEach(memoryNotes.prefix(30)) { note in
                                settingsDivider()
                                settingsRow(alignment: .top) {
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
    /// Native rounded surface card used across Settings panes for calm hierarchy and alignment.
    private struct OrbitSettingsCard<Content: View>: View {
        @ViewBuilder let content: () -> Content

        var body: some View {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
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
                            NSWorkspace.shared.open(url)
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
                        .tint(deviceLink.lifecycle == .linking ? .secondary : .accentColor)
                        .opacity(deviceLink.lifecycle == .linking ? 0.55 : 1.0)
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
