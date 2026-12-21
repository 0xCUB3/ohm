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

    #if os(macOS)
        enum MacPane: String, CaseIterable, Identifiable, Hashable {
            case general
            case tabs
            case spaces
            case privacy
            case passwords
            case providers
            case devices
            case advanced

            var id: String { rawValue }

            var title: String {
                switch self {
                case .general: String(localized: "General")
                case .tabs: String(localized: "Tabs")
                case .spaces: String(localized: "Spaces")
                case .privacy: String(localized: "Privacy")
                case .passwords: String(localized: "Passwords")
                case .providers: String(localized: "Providers")
                case .devices: String(localized: "Devices")
                case .advanced: String(localized: "Advanced")
                }
            }

            var symbol: String {
                switch self {
                case .general: "gearshape"
                case .tabs: "rectangle.topthird.inset.filled"
                case .spaces: "square.grid.2x2"
                case .privacy: "hand.raised"
                case .passwords: "key"
                case .providers: "cpu"
                case .devices: "laptopcomputer.and.iphone"
                case .advanced: "gearshape.2"
                }
            }

            var preferredContentHeight: CGFloat {
                switch self {
                case .general: 200
                case .tabs: 202
                case .spaces: 340
                case .privacy: 460
                case .passwords: 500
                case .providers: 560
                case .devices: 520
                case .advanced: 500
                }
            }

            var defaultSection: SectionID {
                switch self {
                case .general: .general
                case .tabs: .tabs
                case .spaces: .spaces
                case .privacy: .privacy
                case .passwords: .passwords
                case .providers: .aiAndMemory
                case .devices: .devices
                case .advanced: .shortcuts
                }
            }
        }

        enum PrivacySubpane: String, CaseIterable, Identifiable, Hashable {
            case adBlocker
            case browsingData

            var id: String { rawValue }

            var title: String {
                switch self {
                case .adBlocker: String(localized: "Ad Blocker")
                case .browsingData: String(localized: "Browsing Data")
                }
            }
        }

        enum AdvancedSubpane: String, CaseIterable, Identifiable, Hashable {
            case shortcuts
            case engine
            case extensions

            var id: String { rawValue }

            var title: String {
                switch self {
                case .shortcuts: String(localized: "Shortcuts")
                case .engine: String(localized: "Engine")
                case .extensions: String(localized: "Extensions")
                }
            }
        }
    #endif

    enum SectionID: String, CaseIterable, Identifiable, Hashable {
        case general
        #if os(macOS)
            case tabs
        #endif
        case adBlocker
        case spaces
        #if os(macOS)
            case shortcuts
            case extensions
            case advanced
        #endif
        case aiAndMemory
        case devices
        case passwords
        case privacy

        var id: String { rawValue }

        #if os(macOS)
            var macPane: MacPane {
                switch self {
                case .general: .general
                case .tabs: .tabs
                case .spaces: .spaces
                case .adBlocker, .privacy: .privacy
                case .passwords: .passwords
                case .aiAndMemory: .providers
                case .devices: .devices
                case .shortcuts, .extensions, .advanced: .advanced
                }
            }
        #endif

        var title: String {
            switch self {
            case .general: String(localized: "General")
            #if os(macOS)
                case .tabs: String(localized: "Tabs")
            #endif
            case .adBlocker: String(localized: "Ad Blocker")
            case .spaces: String(localized: "Spaces")
            #if os(macOS)
                case .shortcuts: String(localized: "Shortcuts")
                case .extensions: String(localized: "Extensions")
                case .advanced: String(localized: "Advanced")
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
            #if os(macOS)
                case .tabs: "rectangle.topthird.inset.filled"
            #endif
            case .adBlocker: "shield.lefthalf.filled"
            case .spaces: "square.grid.2x2"
            #if os(macOS)
                case .shortcuts: "keyboard"
                case .extensions: "puzzlepiece.extension"
                case .advanced: "gearshape.2"
            #endif
            case .aiAndMemory: "cpu"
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
                        "suggestions", "working", "thread rows",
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

            static func sidebarGroups(offersExtensions: Bool) -> [SidebarGroup] {
                [
                    SidebarGroup(
                        id: "browser", title: String(localized: "Browser"), items: [.general, .spaces, .adBlocker]),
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
        #endif

        static func from(_ destination: BrowserSettingsDestination?) -> SectionID {
            guard let destination else { return .general }
            switch destination {
            case .adBlocking: return .adBlocker
            case .spaces: return .spaces
            #if os(macOS)
                case .shortcuts: return .shortcuts
                case .extensions: return .extensions
            #endif
            case .ask, .memory, .agents: return .aiAndMemory
            case .devices: return .devices
            case .passwords: return .passwords
            case .privacy: return .privacy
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
        @State private var privacySubpane: PrivacySubpane = .adBlocker
        @State private var advancedSubpane: AdvancedSubpane = .shortcuts
    #else
        var initialSection: SectionID = .general
        @State private var searchQuery = ""
        @State private var splitSelection: SectionID?
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    var onDismiss: (() -> Void)? = nil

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
        #if os(macOS)
            macBody
        #else
            iosBody
        #endif
    }

    // MARK: - Actions - macOS Layout

    #if os(macOS)
        private var availableAdvancedSubpanes: [AdvancedSubpane] {
            browser.core.state.offers(.extensions)
                ? [.shortcuts, .engine, .extensions]
                : [.shortcuts, .engine]
        }

        private var macBody: some View {
            VStack(spacing: 0) {
                macSubpaneHeader(for: sectionSelection.macPane)
                macPaneContent(for: sectionSelection.macPane)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: sectionSelection, initial: true) { _, next in
                syncSubpanes(for: next)
            }
            .onChange(of: browser.core.state.offers(.extensions)) { _, offers in
                if !offers, advancedSubpane == .extensions {
                    advancedSubpane = .shortcuts
                }
            }
        }

        @ViewBuilder
        private func macSubpaneHeader(for pane: MacPane) -> some View {
            switch pane {
            case .privacy:
                subpaneSegmentedBar(
                    options: PrivacySubpane.allCases,
                    selection: $privacySubpane,
                    title: \.title
                )
            case .advanced:
                subpaneSegmentedBar(
                    options: availableAdvancedSubpanes,
                    selection: $advancedSubpane,
                    title: \.title
                )
            case .general, .tabs, .spaces, .passwords, .devices, .providers:
                EmptyView()
            }
        }

        private func subpaneSegmentedBar<Option: Identifiable & Hashable>(
            options: [Option],
            selection: Binding<Option>,
            title: @escaping (Option) -> String
        ) -> some View {
            VStack(spacing: 0) {
                Picker("", selection: selection) {
                    ForEach(options) { option in
                        Text(title(option)).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                Divider()
            }
            .frame(maxWidth: .infinity)
        }

        @ViewBuilder
        private func macPaneContent(for pane: MacPane) -> some View {
            switch pane {
            case .general:
                OrbitGeneralSettingsPane(browser: browser, searchCatalog: searchCatalog)
            case .tabs:
                OrbitTabsSettingsPane()
            case .spaces:
                OrbitSpacesSettingsPane(browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter)
            case .privacy:
                switch privacySubpane {
                case .adBlocker:
                    OrbitAdBlockerSettingsPane(
                        browser: browser,
                        core: browser.core,
                        spaceAccess: spaceAccess,
                        filterListUpdater: filterListUpdater
                    )
                case .browsingData:
                    OrbitPrivacySettingsPane(browser: browser, spaceAccess: spaceAccess)
                }
            case .passwords:
                OrbitVaultSettingsPane(browser: browser, spaceAccess: spaceAccess)
            case .providers:
                OrbitAIMemorySettingsPane(
                    browser: browser,
                    ohm: ohm,
                    focusedProviderID: $focusedProviderID,
                    onOpenDevices: { sectionSelection = .devices }
                )
            case .devices:
                OrbitDevicesSettingsPane(ohm: ohm)
            case .advanced:
                switch advancedSubpane {
                case .shortcuts:
                    OrbitShortcutsSettingsPane(shortcuts: shortcuts)
                case .engine:
                    OrbitEngineSettingsPane(browser: browser)
                case .extensions:
                    BrowserEngineExtensionSettingsPane(browser: browser, spaceAccess: spaceAccess, spaceID: nil)
                }
            }
        }

        private func syncSubpanes(for section: SectionID) {
            switch section {
            case .adBlocker:
                privacySubpane = .adBlocker
            case .privacy:
                privacySubpane = .browsingData
            case .shortcuts:
                advancedSubpane = .shortcuts
            case .extensions:
                advancedSubpane = browser.core.state.offers(.extensions) ? .extensions : .shortcuts
            case .general, .tabs, .spaces, .devices, .passwords, .advanced, .aiAndMemory:
                break
            }
        }
    #endif

    // MARK: - Actions - iOS Layout

    #if !os(macOS)
        private var iosBody: some View {
            let filteredGroups = SectionID.filteredSidebarGroups(
                matching: searchQuery,
                offersExtensions: browser.core.state.offers(.extensions)
            )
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
                iosSectionView(for: activeSection)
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
        }

        @ViewBuilder
        private func iosSectionView(for section: SectionID) -> some View {
            switch section {
            case .general:
                OrbitGeneralSettingsPane(browser: browser, searchCatalog: searchCatalog)
            case .adBlocker:
                OrbitAdBlockerSettingsPane(
                    browser: browser, core: browser.core, spaceAccess: spaceAccess, filterListUpdater: filterListUpdater
                )
            case .spaces:
                OrbitSpacesSettingsPane(browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter)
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

#if os(macOS)
    struct OrbitMacSettingsScrollPane<Content: View>: View {
        @ViewBuilder let content: () -> Content

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 20)
            }
        }
    }

    /// Flat macOS Preferences section with a bold header, aligned body, optional
    /// footer caption, and no surrounding card box.
    struct OrbitMacSettingsSection<Content: View, Footer: View>: View {
        let title: LocalizedStringKey?
        let showsDivider: Bool
        @ViewBuilder let content: () -> Content
        @ViewBuilder let footer: () -> Footer

        init(
            _ title: LocalizedStringKey? = nil,
            showsDivider: Bool = true,
            @ViewBuilder content: @escaping () -> Content,
            @ViewBuilder footer: @escaping () -> Footer
        ) {
            self.title = title
            self.showsDivider = showsDivider
            self.content = content
            self.footer = footer
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                if let title {
                    Text(title)
                        .font(.headline)
                }
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                footer()
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if showsDivider {
                    Divider()
                        .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    extension OrbitMacSettingsSection where Footer == EmptyView {
        init(
            _ title: LocalizedStringKey? = nil,
            showsDivider: Bool = true,
            @ViewBuilder content: @escaping () -> Content
        ) {
            self.init(title, showsDivider: showsDivider, content: content) {
                EmptyView()
            }
        }
    }
#endif
