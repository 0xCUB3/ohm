import OhmCore
import SwiftUI

extension EnvironmentValues {
    @Entry var filterListUpdater: BrowserFilterListUpdater?
}

extension Binding where Value == Bool {
    static func isPresent<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )
    }
}

/// The unified Orbit Settings experience shared by macOS (dedicated native
/// `NSWindow`) and iOS/iPadOS (native `NavigationSplitView` sheet).
struct OrbitSettingsView: View {
    // MARK: - Types

    enum SectionID: String, CaseIterable, Identifiable, Hashable {
        case general
        case adBlocker
        case spaces
        #if os(macOS)
            case shortcuts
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
                case .shortcuts: String(localized: "Shortcuts")
                case .extensions: String(localized: "Extensions")
            #endif
            case .aiAndMemory:
                #if os(macOS)
                    String(localized: "Providers")
                #else
                    String(localized: "Ask & Memory")
                #endif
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
                case .shortcuts: "keyboard"
                case .extensions: "puzzlepiece.extension"
            #endif
            case .aiAndMemory: "cpu"
            case .devices: "laptopcomputer.and.iphone"
            case .passwords: "key"
            case .privacy: "hand.raised"
            }
        }

        private var searchKeywords: [String] {
            switch self {
            case .general:
                [
                    "appearance", "theme", "dark", "light", "app icon", "sidebar", "favorites",
                    "search", "search engine", "command bar", "browser engine", "engine", "webkit",
                    "chromium", "thread rows", "working",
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
                case .shortcuts:
                    [
                        "shortcut", "shortcuts", "keyboard", "hotkey", "hotkeys", "keybind",
                        "keybinding", "rebind", "remap", "keys",
                    ]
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

        static func sidebarGroups(offersExtensions: Bool) -> [SidebarGroup] {
            #if os(macOS)
                let browserItems: [SectionID] =
                    offersExtensions
                    ? [.general, .spaces, .adBlocker, .shortcuts, .extensions]
                    : [.general, .spaces, .adBlocker, .shortcuts]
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

        static func filteredSidebarGroups(matching query: String, offersExtensions: Bool) -> [SidebarGroup] {
            let groups = sidebarGroups(offersExtensions: offersExtensions)
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized.isEmpty { return groups }
            return groups.compactMap { group in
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
            #if os(macOS)
                case "shortcuts": return .shortcuts
            #endif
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

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting
    #if os(macOS)
        let shortcuts: BrowserShortcutStore
        @Binding var sectionSelection: SectionID
        @Binding var focusedProviderID: String?
    #else
        var initialSection: SectionID = .general
        @State private var splitSelection: SectionID?
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    var onDismiss: (() -> Void)? = nil

    @State private var searchQuery = ""
    @State private var searchCatalog: BrowserSearchCatalog
    #if os(macOS)
        @FocusState private var isSearchFocused: Bool
    #endif

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.filterListUpdater) private var filterListUpdater

    // MARK: - Initializers

    #if os(macOS)
        init(
            browser: BrowserStore,
            spaceAccess: BrowserSpaceAccessController,
            dataDeleter: any BrowserSpaceDataDeleting,
            shortcuts: BrowserShortcutStore,
            selection: Binding<SectionID>,
            focusedProviderID: Binding<String?> = .constant(nil),
            onDismiss: (() -> Void)? = nil
        ) {
            self.browser = browser
            self.spaceAccess = spaceAccess
            self.dataDeleter = dataDeleter
            self.shortcuts = shortcuts
            _sectionSelection = selection
            _focusedProviderID = focusedProviderID
            self.onDismiss = onDismiss
            _searchCatalog = State(initialValue: BrowserSearchCatalog(core: browser.core))
        }
    #else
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
            _splitSelection = State(initialValue: initialSection == .general ? nil : initialSection)
            _searchCatalog = State(initialValue: BrowserSearchCatalog(core: browser.core))
        }
    #endif

    // MARK: - Body

    var body: some View {
        let filteredGroups = SectionID.filteredSidebarGroups(
            matching: searchQuery,
            offersExtensions: browser.core.state.offers(.extensions)
        )

        #if os(macOS)
            NavigationSplitView {
                List(selection: $sectionSelection) {
                    ForEach(filteredGroups) { group in
                        Section(group.title) {
                            ForEach(group.items) { section in
                                Label(section.title, systemImage: section.symbol)
                                    .symbolRenderingMode(.monochrome)
                                    .tag(section)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .overlay {
                    if filteredGroups.isEmpty {
                        ContentUnavailableView.search(text: searchQuery)
                    }
                }
                .searchable(text: $searchQuery, placement: .sidebar, prompt: Text("Search"))
                .searchFocused($isSearchFocused)
                .background {
                    Button("") { isSearchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .hidden()
                }
                .onSubmit(of: .search) {
                    if let first = filteredGroups.first?.items.first {
                        sectionSelection = first
                    }
                }
                .navigationSplitViewColumnWidth(min: 196, ideal: 216, max: 260)
            } detail: {
                sectionView(for: sectionSelection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle(sectionSelection.title)
            }
            .navigationSplitViewStyle(.balanced)
            .onChange(of: searchQuery) { _, query in
                let matches = SectionID.filteredSidebarGroups(
                    matching: query,
                    offersExtensions: browser.core.state.offers(.extensions)
                ).flatMap(\.items)
                if !matches.isEmpty, !matches.contains(sectionSelection), let first = matches.first {
                    sectionSelection = first
                }
            }
        #else
            NavigationSplitView {
                List(selection: $splitSelection) {
                    ForEach(filteredGroups) { group in
                        Section(group.title) {
                            ForEach(group.items) { section in
                                NavigationLink(value: section) {
                                    Label(section.title, systemImage: section.symbol)
                                        .symbolRenderingMode(.monochrome)
                                }
                            }
                        }
                    }
                }
                .overlay {
                    if filteredGroups.isEmpty {
                        ContentUnavailableView.search(text: searchQuery)
                    }
                }
                .searchable(text: $searchQuery, prompt: Text("Search"))
                .navigationTitle("Settings")
                .toolbar {
                    if horizontalSizeClass == .compact { doneToolbar }
                }
            } detail: {
                let activeSection = splitSelection ?? .general
                sectionView(for: activeSection)
                    .navigationTitle(activeSection.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { doneToolbar }
            }
            .onAppear {
                if horizontalSizeClass == .regular, splitSelection == nil {
                    splitSelection = .general
                }
            }
            .onChange(of: initialSection) { _, newValue in
                splitSelection = (horizontalSizeClass == .compact && newValue == .general) ? nil : newValue
            }
        #endif
    }

    // MARK: - Actions - Sections

    @ViewBuilder
    private func sectionView(for section: SectionID) -> some View {
        switch section {
        case .general:
            OrbitGeneralSettingsPane(browser: browser, searchCatalog: searchCatalog)
        case .adBlocker:
            OrbitAdBlockerSettingsPane(browser: browser, core: browser.core, filterListUpdater: filterListUpdater)
        case .spaces:
            OrbitSpacesSettingsPane(browser: browser, dataDeleter: dataDeleter)
        #if os(macOS)
            case .shortcuts:
                OrbitShortcutsSettingsPane(shortcuts: shortcuts)
            case .extensions:
                BrowserEngineExtensionSettingsPane(browser: browser, spaceAccess: spaceAccess, spaceID: nil)
        #endif
        case .aiAndMemory:
            #if os(macOS)
                OrbitAIMemorySettingsPane(
                    browser: browser,
                    ohm: ohm,
                    focusedProviderID: $focusedProviderID,
                    onOpenDevices: { selectSection(.devices) }
                )
            #else
                OrbitAIMemorySettingsPane(browser: browser, ohm: ohm, onOpenDevices: { selectSection(.devices) })
            #endif
        case .devices:
            OrbitDevicesSettingsPane(ohm: ohm)
        case .passwords:
            OrbitVaultSettingsPane(browser: browser, spaceAccess: spaceAccess)
        case .privacy:
            OrbitPrivacySettingsPane(browser: browser, spaceAccess: spaceAccess)
        }
    }

    private func selectSection(_ section: SectionID) {
        #if os(macOS)
            sectionSelection = section
        #else
            splitSelection = section
        #endif
    }

    #if !os(macOS)
        @ToolbarContentBuilder
        private var doneToolbar: some ToolbarContent {
            if let onDismiss {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    #endif
}

// MARK: - Shared Settings Components

struct OrbitSettingsProgressRow: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
    }
}

struct OrbitSettingsSpacePickerSection: View {
    let spaces: [SpaceModel]
    @Binding var selection: UUID?

    var body: some View {
        if spaces.count > 1 {
            Section("Space") {
                Picker("Space", selection: $selection) {
                    ForEach(spaces) { space in
                        Text(space.settings.name).tag(Optional(space.id))
                    }
                }
            }
        }
    }
}
