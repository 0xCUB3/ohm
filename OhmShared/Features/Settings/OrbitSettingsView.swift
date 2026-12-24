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

/// The unified Orbit Settings experience shared by macOS (Safari-style native
/// `NSWindow` with an icon toolbar) and iOS/iPadOS (native `NavigationSplitView` sheet).
struct OrbitSettingsView: View {
    // MARK: - Types

    /// The Settings sections. On the Mac each is a pane, in the toolbar's order, which is Safari's with Ohm's own
    /// beside their nearest relative.
    enum SectionID: String, CaseIterable, Identifiable, Hashable {
        case general
        #if os(macOS)
            case tabs
        #endif
        case passwords
        #if os(macOS)
            case search
        #endif
        case privacy
        case adBlocker
        case spaces
        case extensions
        case aiAndMemory
        case devices
        #if os(macOS)
            case shortcuts
            case advanced
            case featureFlags
        #endif

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: String(localized: "General")
            #if os(macOS)
                case .tabs: String(localized: "Tabs")
                case .search: String(localized: "Search")
            #endif
            case .adBlocker: String(localized: "Ad Blocker")
            case .spaces: String(localized: "Spaces")
            case .extensions: String(localized: "Extensions")
            #if os(macOS)
                case .shortcuts: String(localized: "Shortcuts")
                case .advanced: String(localized: "Advanced")
                case .featureFlags: String(localized: "Feature Flags")
            #endif
            case .aiAndMemory:
                #if os(macOS)
                    String(localized: "Ask")
                #else
                    String(localized: "Ask & Memory")
                #endif
            case .devices: String(localized: "Devices")
            case .passwords:
                String(localized: "Passwords")
            case .privacy: String(localized: "Privacy")
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            #if os(macOS)
                case .tabs: "square.on.square"
                case .search: "magnifyingglass"
            #endif
            case .adBlocker: "shield.lefthalf.filled"
            case .spaces: "square.grid.2x2"
            case .extensions: "puzzlepiece.extension"
            #if os(macOS)
                case .shortcuts: "keyboard"
                case .advanced: "gearshape.2"
                case .featureFlags: "flag.2.crossed"
            #endif
            case .aiAndMemory:
                #if os(macOS)
                    "bubble.left.and.text.bubble.right"
                #else
                    "cpu"
                #endif
            case .devices: "laptopcomputer.and.iphone"
            case .passwords: "key"
            case .privacy: "hand.raised"
            }
        }

        #if !os(macOS)
            private var searchKeywords: [String] {
                switch self {
                case .general:
                    [
                        "appearance", "theme", "dark", "light", "search", "search engine",
                        "suggestions", "working", "thread rows", "startup", "new tab", "private", "icon",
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
                        "extension", "extensions", "add-on", "addon", "chrome", "web store", "plugin", "plugins",
                    ]
                case .aiAndMemory:
                    [
                        "ai", "ask", "agent", "agents", "memory", "vault", "notes", "mac", "default mac",
                    ]
                case .devices:
                    [
                        "device", "devices", "sync", "icloud", "cloud", "conflict", "link",
                        "device link", "pair", "pairing", "mac", "iphone", "ipad", "handoff",
                        "network", "nearby", "invite",
                    ]
                case .passwords:
                    [
                        "password", "passwords", "vault", "passkey", "passkeys", "totp", "2fa",
                        "otp", "autofill", "credentials", "login", "keychain", "import", "cxf",
                    ]
                case .privacy:
                    [
                        "privacy", "security", "clear", "browsing data", "history", "cache", "cookies",
                        "website data", "storage", "remove",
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
                        items: [.general, .spaces, .adBlocker, .extensions]),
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
        #endif

        static func from(_ destination: BrowserSettingsDestination?) -> SectionID {
            guard let destination else { return .general }
            switch destination {
            case .adBlocking: return .adBlocker
            case .spaces: return .spaces
            case .extensions: return .extensions
            #if os(macOS)
                case .tabs: return .tabs
                case .search: return .search
                case .shortcuts: return .shortcuts
                case .advanced: return .advanced
                case .featureFlags: return .featureFlags
            #endif
            case .ask, .memory, .agents: return .aiAndMemory
            case .devices: return .devices
            case .passwords: return .passwords
            case .privacy: return .privacy
            default: return .general
            }
        }

        #if os(macOS)
            /// Whether the toolbar offers Feature Flags, which Advanced turns on.
            static let showsFeatureFlagsKey = "ohm.settings.showsFeatureFlags"

            /// The panes the toolbar offers: Extensions where an engine runs them, and Feature Flags once asked for.
            static func panes(offersExtensions: Bool, showsFeatureFlags: Bool) -> [SectionID] {
                allCases.filter {
                    switch $0 {
                    case .extensions: offersExtensions
                    case .featureFlags: showsFeatureFlags
                    default: true
                    }
                }
            }
        #endif
    }

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting
    #if os(macOS)
        let shortcuts: BrowserShortcutStore
        @Binding var sectionSelection: SectionID
        @Binding var focusedProviderID: String?
        /// Has the window take the height of the pane it shows.
        let onHeightChange: (CGFloat) -> Void
    #else
        var initialSection: SectionID = .general
        @State private var searchQuery = ""
        @State private var splitSelection: SectionID?
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
        var onDismiss: (() -> Void)? = nil
    #endif

    @State private var searchCatalog: BrowserSearchCatalog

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
            focusedProviderID: Binding<String?>,
            onHeightChange: @escaping (CGFloat) -> Void
        ) {
            self.browser = browser
            self.spaceAccess = spaceAccess
            self.dataDeleter = dataDeleter
            self.shortcuts = shortcuts
            _sectionSelection = selection
            _focusedProviderID = focusedProviderID
            self.onHeightChange = onHeightChange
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
        #if os(macOS)
            macBody
        #else
            iosBody
        #endif
    }

    // MARK: - Actions - macOS Layout

    #if os(macOS)
        /// The pane at its own height, which the window takes. It scrolls only on a screen too short for it.
        private var macBody: some View {
            ScrollView {
                macPane
                    .frame(width: OrbitSettingsMetrics.paneWidth)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        onHeightChange($0)
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            // They would flash while the window grows to a taller pane.
            .scrollIndicators(.never)
        }

        @ViewBuilder
        private var macPane: some View {
            switch sectionSelection {
            case .general:
                OrbitGeneralSettingsPane(searchCatalog: searchCatalog)
            case .tabs:
                OrbitTabsSettingsPane(core: browser.core)
            case .passwords:
                OrbitVaultSettingsPane(browser: browser, spaceAccess: spaceAccess)
            case .search:
                OrbitSearchSettingsPane(searchCatalog: searchCatalog)
            case .privacy:
                OrbitPrivacySettingsPane(browser: browser, spaceAccess: spaceAccess)
            case .adBlocker:
                OrbitAdBlockerSettingsPane(
                    browser: browser, core: browser.core, spaceAccess: spaceAccess, filterListUpdater: filterListUpdater
                )
            case .spaces:
                OrbitSpacesSettingsPane(browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter)
            case .extensions:
                OrbitExtensionsSettingsPane(browser: browser, spaceAccess: spaceAccess)
                    .frame(minHeight: OrbitSettingsMetrics.listHeight)
            case .aiAndMemory:
                OrbitAIMemorySettingsPane(browser: browser, ohm: ohm, focusedProviderID: $focusedProviderID)
            case .devices:
                OrbitDevicesSettingsPane(ohm: ohm)
            case .shortcuts:
                OrbitShortcutsSettingsPane(shortcuts: shortcuts)
            case .advanced:
                OrbitAdvancedSettingsPane(browser: browser, commandLineFailure: ohm?.commandLineFailure)
            case .featureFlags:
                OrbitFeatureFlagsSettingsPane()
            }
        }
    #endif

    // MARK: - Actions - iOS Layout

    #if !os(macOS)
        private var iosBody: some View {
            let filteredGroups = SectionID.filteredSidebarGroups(matching: searchQuery)
            return NavigationSplitView {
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
                // A stack of its own, so what a section leads to has a way back on iPad.
                NavigationStack {
                    iosSectionView(for: activeSection)
                        .navigationTitle(activeSection.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { doneToolbar }
                }
                .id(activeSection)
            }
            .onAppear {
                if horizontalSizeClass == .regular, splitSelection == nil {
                    splitSelection = .general
                }
            }
            .onChange(of: initialSection) { _, newValue in
                splitSelection = (horizontalSizeClass == .compact && newValue == .general) ? nil : newValue
            }
        }

        @ViewBuilder
        private func iosSectionView(for section: SectionID) -> some View {
            switch section {
            case .general:
                OrbitGeneralSettingsPane(searchCatalog: searchCatalog, core: browser.core)
            case .adBlocker:
                OrbitAdBlockerSettingsPane(
                    browser: browser, core: browser.core, spaceAccess: spaceAccess, filterListUpdater: filterListUpdater
                )
            case .spaces:
                OrbitSpacesSettingsPane(browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter)
            case .extensions:
                OrbitMobileExtensionsSettingsPane(browser: browser, spaceAccess: spaceAccess, onDismiss: onDismiss)
            case .aiAndMemory:
                OrbitAIMemorySettingsPane(browser: browser, ohm: ohm, onOpenDevices: { splitSelection = .devices })
            case .devices:
                OrbitDevicesSettingsPane(ohm: ohm)
            case .passwords:
                OrbitVaultSettingsPane(browser: browser, spaceAccess: spaceAccess)
            case .privacy:
                OrbitPrivacySettingsPane(browser: browser, spaceAccess: spaceAccess)
            }
        }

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
