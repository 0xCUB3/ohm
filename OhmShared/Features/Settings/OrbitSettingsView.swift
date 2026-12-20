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
            case .general: "gearshape.fill"
            case .adBlocker: "shield.lefthalf.filled"
            case .spaces: "square.grid.2x2.fill"
            #if os(macOS)
                case .shortcuts: "keyboard.fill"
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
                case .shortcuts: Color(red: 0.36, green: 0.44, blue: 0.78)
                case .extensions: Color(red: 0.88, green: 0.52, blue: 0.18)
            #endif
            case .aiAndMemory: Color(red: 0.44, green: 0.36, blue: 0.88)
            case .devices: Color(red: 0.14, green: 0.62, blue: 0.68)
            case .passwords: Color(red: 0.84, green: 0.60, blue: 0.16)
            case .privacy: Color(red: 0.84, green: 0.27, blue: 0.38)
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

        static var sidebarGroups: [SidebarGroup] {
            #if os(macOS)
                let browserItems: [SectionID] = [.general, .spaces, .adBlocker, .shortcuts, .extensions]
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
            case "shortcuts":
                #if os(macOS)
                    return .shortcuts
                #else
                    return .general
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

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let dataDeleter: any BrowserSpaceDataDeleting
    #if os(macOS)
        var shortcuts: BrowserShortcutStore? = nil
    #endif
    var initialSection: SectionID = .general
    var onDismiss: (() -> Void)? = nil

    @State private var selection: SectionID
    @State private var searchQuery = ""
    #if os(macOS)
        @State private var history: [SectionID]
        @State private var historyIndex: Int = 0
        @FocusState private var isSearchFocused: Bool
    #else
        @State private var splitSelection: SectionID?
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var searchCatalog: BrowserSearchCatalog

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.filterListUpdater) private var filterListUpdater

    #if os(macOS)
        init(
            browser: BrowserStore,
            spaceAccess: BrowserSpaceAccessController,
            dataDeleter: any BrowserSpaceDataDeleting,
            shortcuts: BrowserShortcutStore? = nil,
            initialSection: SectionID = .general,
            onDismiss: (() -> Void)? = nil
        ) {
            self.browser = browser
            self.spaceAccess = spaceAccess
            self.dataDeleter = dataDeleter
            self.shortcuts = shortcuts
            self.initialSection = initialSection
            self.onDismiss = onDismiss
            _selection = State(initialValue: initialSection)
            _history = State(initialValue: [initialSection])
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
            _selection = State(initialValue: initialSection)
            _splitSelection = State(initialValue: initialSection == .general ? nil : initialSection)
            _searchCatalog = State(initialValue: BrowserSearchCatalog(core: browser.core))
        }
    #endif

    var body: some View {
        let filteredGroups = SectionID.filteredSidebarGroups(matching: searchQuery)

        #if os(macOS)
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
                    .orbitSettingsChromePill(fillOpacity: 0.06)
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
                            .orbitSettingsChromePill(fillOpacity: 0.045)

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
            NavigationSplitView {
                List(selection: $splitSelection) {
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
                if let shortcuts {
                    OrbitShortcutsSettingsPane(shortcuts: shortcuts)
                }
            case .extensions:
                BrowserEngineExtensionSettingsPane(browser: browser, spaceAccess: spaceAccess, spaceID: nil)
        #endif
        case .aiAndMemory:
            OrbitAIMemorySettingsPane(browser: browser, ohm: ohm, onOpenDevices: { selectSection(.devices) })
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
            navigate(to: section)
        #else
            splitSelection = section
        #endif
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
    #else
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
    extension View {
        fileprivate func orbitSettingsChromePill(fillOpacity: Double) -> some View {
            background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(fillOpacity))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            }
        }
    }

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
