import OhmCore
import SwiftUI

extension EnvironmentValues {
    @Entry var filterListUpdater: BrowserFilterListUpdater?
}

extension Binding where Value == Bool {
    static func isPresent<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

/// The unified Orbit Settings experience shared by macOS and iOS/iPadOS.
struct OrbitSettingsView: View {
    // MARK: - Types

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

            static let showsFeatureFlagsKey = "ohm.settings.showsFeatureFlags"
        #endif

        var id: String { rawValue }
        var title: String { metadata.title }
        var symbol: String { metadata.symbol }

        private var metadata: (title: String, symbol: String) {
            switch self {
            case .general: (String(localized: "General"), "gearshape")
            case .passwords: (String(localized: "Passwords"), "key")
            case .privacy: (String(localized: "Privacy"), "hand.raised")
            case .adBlocker: (String(localized: "Ad Blocker"), "shield.lefthalf.filled")
            case .spaces: (String(localized: "Spaces"), "square.grid.2x2")
            case .extensions: (String(localized: "Extensions"), "puzzlepiece.extension")
            case .devices: (String(localized: "Devices"), "laptopcomputer.and.iphone")
            #if os(macOS)
                case .tabs: (String(localized: "Tabs"), "square.on.square")
                case .search: (String(localized: "Search"), "magnifyingglass")
                case .shortcuts: (String(localized: "Shortcuts"), "keyboard")
                case .advanced: (String(localized: "Advanced"), "gearshape.2")
                case .featureFlags: (String(localized: "Feature Flags"), "flag.2.crossed")
                case .aiAndMemory: (String(localized: "Agents"), "bubble.left.and.text.bubble.right")
            #else
                case .aiAndMemory: (String(localized: "Agents"), "cpu")
            #endif
            }
        }

        @MainActor
        static func from(_ destination: BrowserSettingsDestination?) -> SectionID {
            switch destination {
            case .adBlocking: .adBlocker
            case .spaces: .spaces
            case .extensions: .extensions
            case .ask, .memory, .agents: OhmAIFeatures.shared.isEnabled ? .aiAndMemory : .general
            case .devices: .devices
            case .passwords: .passwords
            case .privacy: .privacy
            #if os(macOS)
                case .tabs: .tabs
                case .search: .search
                case .shortcuts: .shortcuts
                case .advanced: .advanced
                case .featureFlags: .featureFlags
            #endif
            default: .general
            }
        }

        #if os(macOS)
            @MainActor
            static func panes(
                offersExtensions: Bool, showsFeatureFlags: Bool, showsAI: Bool? = nil
            ) -> [SectionID] {
                let showsAI = showsAI ?? OhmAIFeatures.shared.isEnabled
                return allCases.filter {
                    ($0 != .extensions || offersExtensions) && ($0 != .featureFlags || showsFeatureFlags)
                        && ($0 != .aiAndMemory || showsAI)
                }
            }
        #else
            struct SidebarGroup: Identifiable {
                let id: String
                let title: String
                let items: [SectionID]
            }

            @MainActor
            static func sidebarGroups(showsAI: Bool? = nil) -> [SidebarGroup] {
                let showsAI = showsAI ?? OhmAIFeatures.shared.isEnabled
                let secondaryGroup: SidebarGroup =
                    showsAI
                    ? .init(id: "agents", title: String(localized: "Agents"), items: [.aiAndMemory, .devices])
                    : .init(id: "devices", title: String(localized: "Devices"), items: [.devices])
                return [
                    .init(
                        id: "browser", title: String(localized: "Browser"),
                        items: [.general, .spaces, .adBlocker, .extensions]),
                    secondaryGroup,
                    .init(id: "privacy", title: String(localized: "Privacy"), items: [.passwords, .privacy]),
                ]
            }

            private var searchKeywords: [String] {
                switch self {
                case .general:
                    [
                        "appearance", "theme", "dark", "light", "accent", "highlight", "color", "colour", "search",
                        "search engine", "suggestions", "working", "thread rows", "startup", "new tab", "private",
                        "icon",
                    ]
                case .adBlocker:
                    [
                        "ad block", "adblock", "ad blocker", "blocker", "content blocking", "filter", "filter lists",
                        "exception", "exceptions", "tracker", "trackers",
                    ]
                case .spaces:
                    ["space", "spaces", "profile", "profiles", "cookies", "isolated", "workspace", "rename", "delete"]
                case .extensions:
                    ["extension", "extensions", "add-on", "addon", "chrome", "web store", "plugin", "plugins"]
                case .aiAndMemory:
                    ["ai", "ask", "agent", "agents", "ohm agent", "memory", "vault", "notes", "mac", "default mac"]
                case .devices:
                    [
                        "device", "devices", "sync", "icloud", "cloud", "conflict", "link", "device link", "pair",
                        "pairing", "mac", "iphone", "ipad", "handoff", "network", "nearby", "invite",
                    ]
                case .passwords:
                    [
                        "password", "passwords", "vault", "passkey", "passkeys", "totp", "2fa", "otp", "autofill",
                        "credentials", "login", "keychain", "import", "cxf",
                    ]
                case .privacy:
                    [
                        "privacy", "security", "clear", "browsing data", "history", "cache", "cookies", "website data",
                        "storage", "remove",
                    ]
                }
            }

            func matchesSearch(_ normalizedQuery: String, groupTitle: String) -> Bool {
                normalizedQuery.isEmpty || title.lowercased().contains(normalizedQuery)
                    || groupTitle.lowercased().contains(normalizedQuery)
                    || searchKeywords.contains { $0.contains(normalizedQuery) }
            }

            @MainActor
            static func filteredSidebarGroups(
                matching query: String, showsAI: Bool? = nil
            ) -> [SidebarGroup] {
                let groups = sidebarGroups(showsAI: showsAI)
                let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !normalized.isEmpty else { return groups }
                return groups.compactMap { group in
                    let matches = group.items.filter { $0.matchesSearch(normalized, groupTitle: group.title) }
                    return matches.isEmpty ? nil : SidebarGroup(id: group.id, title: group.title, items: matches)
                }
            }
        #endif
    }

    // MARK: - Static Variables

    #if !os(macOS)
        /// Selected sidebar row fill under white text in dark appearance
        /// (`DesignBrandPalette.OhmBlue`, `#BE4E20`, 4.88:1 contrast against white).
        private static let darkSelectionTint = Color(red: 190 / 255, green: 78 / 255, blue: 32 / 255)
    #endif

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting
    #if os(macOS)
        let shortcuts: BrowserShortcutStore
        @Binding var sectionSelection: SectionID
        @Binding var focusedProviderID: String?
        let onHeightChange: (CGFloat) -> Void
        /// The height of the pane shown, which the window keeps unless What’s New needs more.
        @State private var paneHeight: CGFloat = 0
    #else
        var initialSection: SectionID = .general
        @AppStorage(OhmMobileAccentColor.storageKey) private var accentColor = OhmMobileAccentColor.ohm
        @State private var searchQuery = ""
        @State private var splitSelection: SectionID?
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.self) private var environment
        var onDismiss: (() -> Void)? = nil
    #endif
    @State private var searchCatalog: BrowserSearchCatalog
    @State private var showsWhatsNew = false
    private var aiFeatures: OhmAIFeatures { OhmAIFeatures.shared }
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.filterListUpdater) private var filterListUpdater

    // MARK: - Initializers

    #if os(macOS)
        init(
            browser: BrowserStore, spaceAccess: BrowserSpaceAccessController,
            dataDeleter: any BrowserSpaceDataDeleting, shortcuts: BrowserShortcutStore,
            selection: Binding<SectionID>, focusedProviderID: Binding<String?>,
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
            browser: BrowserStore, spaceAccess: BrowserSpaceAccessController,
            dataDeleter: any BrowserSpaceDataDeleting, initialSection: SectionID = .general,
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
            ScrollView {
                macPane.frame(width: OrbitSettingsMetrics.paneWidth)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        paneHeight = $0
                        reportHeight()
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .orbitWhatsNew(isPresented: $showsWhatsNew)
            .onChange(of: showsWhatsNew) { reportHeight() }
            .onChange(of: sectionSelection) { showsWhatsNew = false }
            .onChange(of: aiFeatures.isEnabled, initial: true) { _, enabled in
                if !enabled, sectionSelection == .aiAndMemory { sectionSelection = .general }
            }
        #else
            let filteredGroups = SectionID.filteredSidebarGroups(matching: searchQuery, showsAI: aiFeatures.isEnabled)
            let offersWhatsNew = OrbitWhatsNewView.matchesSearch(searchQuery)
            NavigationSplitView {
                List(selection: $splitSelection) {
                    ForEach(filteredGroups) { group in
                        Section(group.title) {
                            ForEach(group.items) { section in
                                NavigationLink(value: section) {
                                    Label(section.title, systemImage: section.symbol).symbolRenderingMode(.monochrome)
                                }
                            }
                        }
                    }
                    if offersWhatsNew { Section { whatsNewButton } }
                }
                .tint(selectionTint)
                .overlay {
                    if filteredGroups.isEmpty, !offersWhatsNew { ContentUnavailableView.search(text: searchQuery) }
                }
                .searchable(text: $searchQuery, prompt: Text("Search"))
                .navigationTitle("Settings")
                .toolbar { if horizontalSizeClass == .compact { doneToolbar } }
            } detail: {
                let activeSection =
                    (!aiFeatures.isEnabled && splitSelection == .aiAndMemory) ? .general : (splitSelection ?? .general)
                NavigationStack {
                    iosSectionView(for: activeSection)
                        .navigationTitle(activeSection.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { doneToolbar }
                }
                .tint(accentColor.tintColor)
                .id(activeSection)
            }
            .tint(accentColor.tintColor)
            .orbitWhatsNew(isPresented: $showsWhatsNew)
            .onAppear { if horizontalSizeClass == .regular, splitSelection == nil { splitSelection = .general } }
            .onChange(of: initialSection) { _, newValue in
                let target = (!aiFeatures.isEnabled && newValue == .aiAndMemory) ? .general : newValue
                splitSelection = (horizontalSizeClass == .compact && target == .general) ? nil : target
            }
            .onChange(of: aiFeatures.isEnabled, initial: true) { _, enabled in
                if !enabled, splitSelection == .aiAndMemory { splitSelection = .general }
            }
        #endif
    }

    // MARK: - Actions - Platform Layout

    #if !os(macOS)
        /// The accent as the fill of the selected row, darkened in its own hue until the system's white text keeps
        /// 4.5:1 on it. Green and Orange have half that as they are.
        private var selectionTint: Color? {
            guard let accent = accentColor.tintColor else {
                return colorScheme == .dark ? Self.darkSelectionTint : nil
            }
            let color = accent.resolve(in: environment)
            let luminance = 0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
            let most: Float = 1.05 / 4.5 - 0.05
            guard luminance > most else { return accent }
            let share = most / luminance
            return Color(
                .sRGBLinear, red: Double(color.linearRed * share), green: Double(color.linearGreen * share),
                blue: Double(color.linearBlue * share))
        }
    #endif

    private var whatsNewButton: some View {
        Button("What’s New", systemImage: "gift") { showsWhatsNew = true }
    }

    #if os(macOS)
        private func reportHeight() {
            onHeightChange(showsWhatsNew ? max(paneHeight, OrbitWhatsNewView.windowHeight) : paneHeight)
        }

        @ViewBuilder
        private var macPane: some View {
            switch sectionSelection {
            case .general:
                OrbitGeneralSettingsPane(searchCatalog: searchCatalog)
                    .overlay(alignment: .bottomTrailing) { whatsNewButton.padding(OrbitSettingsMetrics.margin) }
            case .tabs: OrbitTabsSettingsPane(core: browser.core)
            case .passwords: OrbitVaultSettingsPane(browser: browser, spaceAccess: spaceAccess)
            case .search: OrbitSearchSettingsPane(searchCatalog: searchCatalog)
            case .privacy: OrbitPrivacySettingsPane(browser: browser, spaceAccess: spaceAccess)
            case .adBlocker:
                OrbitAdBlockerSettingsPane(
                    browser: browser, core: browser.core, spaceAccess: spaceAccess,
                    filterListUpdater: filterListUpdater)
            case .spaces:
                OrbitSpacesSettingsPane(browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter)
            case .extensions:
                OrbitExtensionsSettingsPane(browser: browser, spaceAccess: spaceAccess)
                    .frame(minHeight: OrbitSettingsMetrics.listHeight)
            case .aiAndMemory:
                if aiFeatures.isEnabled {
                    OrbitAIMemorySettingsPane(browser: browser, ohm: ohm, focusedProviderID: $focusedProviderID)
                } else {
                    OrbitGeneralSettingsPane(searchCatalog: searchCatalog)
                }
            case .devices: OrbitDevicesSettingsPane(ohm: ohm)
            case .shortcuts: OrbitShortcutsSettingsPane(shortcuts: shortcuts)
            case .advanced: OrbitAdvancedSettingsPane(browser: browser, commandLineFailure: ohm?.commandLineFailure)
            case .featureFlags: OrbitFeatureFlagsSettingsPane()
            }
        }
    #else
        @ViewBuilder
        private func iosSectionView(for section: SectionID) -> some View {
            switch section {
            case .general: OrbitGeneralSettingsPane(searchCatalog: searchCatalog, core: browser.core)
            case .adBlocker:
                OrbitAdBlockerSettingsPane(
                    browser: browser, core: browser.core, spaceAccess: spaceAccess,
                    filterListUpdater: filterListUpdater)
            case .spaces:
                OrbitSpacesSettingsPane(browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter)
            case .extensions:
                OrbitMobileExtensionsSettingsPane(browser: browser, spaceAccess: spaceAccess, onDismiss: onDismiss)
            case .aiAndMemory:
                if aiFeatures.isEnabled {
                    OrbitAIMemorySettingsPane(browser: browser, ohm: ohm, onOpenDevices: { splitSelection = .devices })
                } else {
                    OrbitGeneralSettingsPane(searchCatalog: searchCatalog, core: browser.core)
                }
            case .devices: OrbitDevicesSettingsPane(ohm: ohm)
            case .passwords: OrbitVaultSettingsPane(browser: browser, spaceAccess: spaceAccess)
            case .privacy: OrbitPrivacySettingsPane(browser: browser, spaceAccess: spaceAccess)
            }
        }

        @ToolbarContentBuilder
        private var doneToolbar: some ToolbarContent {
            if let onDismiss {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss).keyboardShortcut(.cancelAction)
                }
            }
        }
    #endif
}

// MARK: - Shared Settings Components

struct OrbitSettingsProgressRow: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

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
                    ForEach(spaces) { Text($0.settings.name).tag(Optional($0.id)) }
                }
            }
        }
    }
}
