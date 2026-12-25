import SwiftUI

/// Each instance is scoped to one unlocked, nonprivate Space by its host.
struct BrowserStartPage<Favorites: View>: View {
    // MARK: - Static Variables

    #if os(macOS)
        /// 22 pt, as Safari's Start Page headings measure.
        private static var headingFont: Font { .title.bold() }
    #else
        private static var headingFont: Font { .title2.bold() }
    #endif

    // MARK: - Variables

    let space: SpaceModel
    let access: BrowserSpaceAccessController
    let reopen: (UUID) -> Void
    let openAsk: () -> Void
    /// Opens a specific recent chat directly, when the host tracks open chats separately from `openAsk`.
    var openChat: ((BrowserAskThread) -> Void)? = nil
    /// Opens a page another device has open.
    let open: (URL) -> Void
    var bottomOverlayInset: CGFloat = 0
    @ViewBuilder let favorites: () -> Favorites

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(BrowserSync.self) private var sync: BrowserSync?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("ohm.emptyPage.showsFavorites") private var storedShowsFavorites: Bool?
    @AppStorage("ohm.emptyPage.showsDeviceTabs") private var showsDevices = true
    @AppStorage("ohm.emptyPage.showsRecentlyClosedTabs") private var showsClosed = true
    @AppStorage("ohm.emptyPage.showsRecentChats") private var showsChats = false
    @State private var editing = false
    @State private var expanded = false
    /// The other devices whose tabs are all listed.
    @State private var expandedDevices: Set<UUID> = []

    private var showsFavorites: Bool {
        storedShowsFavorites ?? !space.shownPins.isEmpty
    }

    private var showsFavoritesBinding: Binding<Bool> {
        Binding(
            get: { showsFavorites },
            set: { storedShowsFavorites = $0 }
        )
    }

    private var devices: [DeviceTabs] {
        showsDevices && !access.isLocked(space) ? sync?.devices(in: space.id) ?? [] : []
    }

    private var closed: [ArchivedTabState] {
        guard showsClosed, !access.isLocked(space) else { return [] }
        return space.archive.entries.filter(Self.canReopen).sorted { $0.archivedAt > $1.archivedAt }
    }

    private var chats: [BrowserAskThread] {
        guard OhmAIFeatures.shared.isEnabled, showsChats, !access.isLocked(space), let ask = ohm?.intelligence?.ask
        else {
            return []
        }
        return ask.chats(in: space.id)
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { size in
            let columns = min(3, max(1, Int(size.size.width / 320)))
            let tabs = closed
            let threads = chats
            let devices = devices
            let hasFavorites = showsFavorites && !space.shownPins.isEmpty
            let hasDevices = sync != nil && !devices.isEmpty
            let isEmpty = !hasFavorites && !hasDevices && tabs.isEmpty && threads.isEmpty
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    if isEmpty, !access.isLocked(space) { welcome.frame(maxWidth: .infinity) }
                    if hasFavorites { favorites().frame(maxWidth: .infinity) }
                    if let sync {
                        ForEach(devices, id: \.device.id) { deviceTabs($0, sync: sync, columns: columns) }
                    }
                    if !tabs.isEmpty {
                        VStack(spacing: 12) {
                            HStack {
                                Text("Recently Closed Tabs").font(Self.headingFont)
                                Spacer()
                                if tabs.count > columns * 3 {
                                    Button(expanded ? "Show Less" : "Show All") { expanded.toggle() }
                                        .buttonStyle(.borderless)
                                }
                            }
                            LazyVGrid(columns: BrowserStartPageCard.gridColumns[columns - 1]) {
                                ForEach(tabs.prefix(expanded ? tabs.count : columns * 3), id: \.tab.id) { entry in
                                    row {
                                        Text(verbatim: entry.tab.displayTitle).lineLimit(1)
                                    } action: {
                                        guard
                                            space.archive.entries.contains(where: {
                                                $0.tab.id == entry.tab.id && Self.canReopen($0)
                                            })
                                        else { return }
                                        reopen(entry.tab.id)
                                    }
                                }
                            }
                        }
                    }
                    if !threads.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Recent Chats").font(Self.headingFont)
                            LazyVGrid(columns: BrowserStartPageCard.gridColumns[columns - 1]) {
                                ForEach(threads.prefix(columns * 3)) { thread in
                                    row {
                                        chatRow(thread)
                                    } action: {
                                        guard threads.contains(where: { $0.id == thread.id }) else { return }
                                        if let openChat {
                                            openChat(thread)
                                        } else {
                                            ohm?.intelligence?.ask.show(thread.id)
                                            openAsk()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    #if os(iOS)
                        syncPill.frame(maxWidth: .infinity)
                        editButton.frame(maxWidth: .infinity)
                    #endif
                }
                .frame(maxWidth: columns == 1 ? 492 : 1096)
                .padding(24)
                #if os(macOS)
                    .padding(.top, Self.topRoom(in: size.size.height))
                #endif
                .frame(maxWidth: .infinity, alignment: .top)
            }
            #if os(macOS)
                .background(Color(nsColor: .underPageBackgroundColor))
                .overlay(alignment: .bottomLeading) { syncPill.padding(16) }
                .overlay(alignment: .bottomTrailing) { editButton.padding(16) }
            #else
                .safeAreaPadding(.bottom, bottomOverlayInset)
                .background(Color(uiColor: .systemGroupedBackground))
            #endif
        }
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: sync?.state)
        .task(id: OhmAIFeatures.shared.isEnabled && showsChats) {
            if OhmAIFeatures.shared.isEnabled && showsChats && !access.isLocked(space) { _ = ohm?.activate() }
        }
    }

    /// What to do first while no section has anything to show.
    private var welcome: some View {
        ContentUnavailableView {
            Label("Welcome to Ohm", systemImage: "globe")
        } description: {
            Text("Search or enter a website in the address field. Your pinned and recently closed tabs appear here.")
        } actions: {
            if OhmAIFeatures.shared.isEnabled, ohm != nil {
                Button("Ask", systemImage: "sparkles", action: openAsk)
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }

    @ViewBuilder
    private var syncPill: some View {
        if let state = sync?.state, let text = state.text,
            state == .syncing || state == .needsYou(.signInToICloud) || state.isStopped
        {
            HStack(spacing: 6) {
                if state == .syncing {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: state == .needsYou(.signInToICloud) ? "icloud.slash" : "exclamationmark.icloud")
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: text).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.fill.tertiary, in: .capsule)
            .transition(OhmMotion.inPlaceTransition)
        }
    }

    private var editButton: some View {
        let button = Button("Edit") { editing.toggle() }.buttonStyle(.bordered).buttonBorderShape(.capsule)
        let content = VStack(alignment: .leading, spacing: 12) {
            Toggle("Favorites", systemImage: "star", isOn: showsFavoritesBinding)
            Toggle("Tabs from Other Devices", systemImage: "macbook.and.iphone", isOn: $showsDevices)
            Toggle("Recently Closed Tabs", systemImage: "clock.arrow.circlepath", isOn: $showsClosed)
            if OhmAIFeatures.shared.isEnabled {
                Toggle("Recent Chats", systemImage: "bubble.left.and.bubble.right", isOn: $showsChats)
            }
        }
        .padding().frame(width: 260)
        #if os(macOS)
            return button.ohmPopover(isPresented: $editing, arrowEdge: .top) { content }
        #else
            return button.popover(isPresented: $editing) { content.presentationCompactAdaptation(.popover) }
        #endif
    }

    // MARK: - Actions - Layout

    #if os(macOS)
        /// The room above the first section, which stays put as the others load.
        private static func topRoom(in height: CGFloat) -> CGFloat { min(112, max(40, height * 0.12)) }
    #endif

    // MARK: - Actions - Shortcuts

    private static func canReopen(_ entry: ArchivedTabState) -> Bool {
        !entry.reason.isExplicitDeletion && entry.tab.surface.showsPage
    }

    /// The linked Mac that `device` is, while it can be reached. Sync and linking name devices each in their own way.
    private func reachableMac(for device: SyncDevice) -> BrowserLinkedDevice? {
        let macs = ohm?.intelligence?.deviceLink.pairedMacs.filter(\.isReachable) ?? []
        if let mac = macs.first(where: { $0.id == device.id }) { return mac }
        let named = macs.filter { $0.name == device.name }
        return named.count == 1 ? named[0] : nil
    }

    /// The tabs `device` used last in this Space, and the rest once asked for.
    private func deviceTabs(_ device: DeviceTabs, sync: BrowserSync, columns: Int) -> some View {
        let isExpanded = expandedDevices.contains(device.device.id)
        let few = max(4, columns * 2)
        return VStack(spacing: 12) {
            HStack {
                Text(device.heading).font(Self.headingFont)
                if let mac = reachableMac(for: device.device) {
                    OrbitViewScreenButton(macID: mac.id, macName: mac.name)
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                        .help("View \(mac.name)’s Screen")
                }
                Spacer()
                if device.tabs.count > few {
                    Button(isExpanded ? "Show Less" : "Show All") {
                        expandedDevices.formSymmetricDifference([device.device.id])
                    }
                    .buttonStyle(.borderless)
                }
            }
            LazyVGrid(columns: BrowserStartPageCard.gridColumns[columns - 1]) {
                ForEach(device.tabs.prefix(isExpanded ? device.tabs.count : few), id: \.id) { tab in
                    BrowserDeviceTabRow(
                        tab: tab, deviceName: device.device.name, sync: sync, card: BrowserStartPageCard(), open: open)
                }
            }
        }
    }

    /// A chat with its state, when it last did something, and what it is doing or came to.
    @ViewBuilder
    private func chatRow(_ thread: BrowserAskThread) -> some View {
        if let ask = ohm?.intelligence?.ask {
            OrbitAskSidebarRowContent(
                snapshot: .from(thread: thread, ask: ask), showHost: false, isSelected: false,
                summary: thread.shortLiveSummary
            )
            .padding(.vertical, 8)
        }
    }

    private func row(@ViewBuilder content: () -> some View, action: @escaping () -> Void) -> some View {
        Button(action: action, label: content).buttonStyle(BrowserStartPageCardStyle())
    }
}

/// Lays a button on a start page's card, which darkens while it is pressed.
private struct BrowserStartPageCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(BrowserStartPageCard(isPressed: configuration.isPressed))
    }
}

/// What everything to click on a start page lies on.
struct BrowserStartPageCard: ViewModifier {
    static let gridColumns = (1...3).map { Array(repeating: GridItem(.flexible()), count: $0) }
    var isPressed = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func body(content: Content) -> some View {
        // Half a one-line row, so that one is a capsule and a taller one keeps its corners.
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(.primary.opacity(isPressed ? 0.1 : isHovered ? 0.05 : 0), in: shape)
            #if os(macOS)
                .background(
                    Color(nsColor: colorScheme == .dark ? .quaternaryLabelColor : .controlBackgroundColor),
                    in: shape)
            #else
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            #endif
            .contentShape(shape)
            .onHover { hovering in
                withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                    isHovered = hovering
                }
            }
    }
}
