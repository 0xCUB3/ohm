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
    let spaceForTab: (UUID) -> UUID?
    let reopen: (UUID) -> Void
    let openAsk: () -> Void
    var editSpace: () -> Void = {}
    var bottomOverlayInset: CGFloat = 0
    @ViewBuilder let favorites: () -> Favorites

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @AppStorage("ohm.emptyPage.showsFavorites") private var storedShowsFavorites: Bool?
    @AppStorage("ohm.emptyPage.showsRecentlyClosedTabs") private var showsClosed = true
    @AppStorage("ohm.emptyPage.showsRecentChats") private var showsChats = false
    @State private var editing = false
    @State private var expanded = false

    private var showsFavorites: Bool {
        storedShowsFavorites ?? !space.shownPins.isEmpty
    }

    private var showsFavoritesBinding: Binding<Bool> {
        Binding(
            get: { showsFavorites },
            set: { storedShowsFavorites = $0 }
        )
    }

    private var closed: [ArchivedTabState] {
        guard showsClosed, !access.isLocked(space) else { return [] }
        return space.archive.entries.filter { !$0.reason.isExplicitDeletion && $0.tab.surface.showsPage }
            .sorted { $0.archivedAt > $1.archivedAt }
    }

    private var chats: [BrowserAskThread] {
        guard showsChats, !access.isLocked(space), let ask = ohm?.intelligence?.ask else { return [] }
        return ask.chats(
            in: space.id, within: AskScope(isSpaceLocked: access.lockedSpaceIDs.contains, spaceIDForTab: spaceForTab))
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { size in
            let columns = min(3, max(1, Int(size.size.width / 320)))
            let tabs = closed
            let threads = chats
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    if let folder = BrowserSpaceFolders.shared[space.id], !access.isLocked(space) {
                        BrowserStartPageNote(
                            folder: folder, headingFont: Self.headingFont, editSpace: editSpace)
                    }
                    if showsFavorites && !space.shownPins.isEmpty { favorites().frame(maxWidth: .infinity) }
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
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: columns)) {
                                ForEach(tabs.prefix(expanded ? tabs.count : columns * 3), id: \.tab.id) { entry in
                                    row {
                                        Text(verbatim: entry.tab.displayTitle).lineLimit(1)
                                    } action: {
                                        guard closed.contains(where: { $0.tab.id == entry.tab.id }) else { return }
                                        reopen(entry.tab.id)
                                    }
                                }
                            }
                        }
                    }
                    if !threads.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Recent Chats").font(Self.headingFont)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: columns)) {
                                ForEach(threads.prefix(columns * 3)) { thread in
                                    row {
                                        chatRow(thread)
                                    } action: {
                                        guard chats.contains(where: { $0.id == thread.id }) else { return }
                                        ohm?.intelligence?.ask.selectThread(
                                            thread.id,
                                            within: AskScope(
                                                isSpaceLocked: access.lockedSpaceIDs.contains,
                                                spaceIDForTab: spaceForTab))
                                        openAsk()
                                    }
                                }
                            }
                        }
                    }
                    #if os(iOS)
                        editButton.frame(maxWidth: .infinity)
                    #endif
                }
                .frame(maxWidth: columns == 1 ? 492 : 1096)
                .padding(24)
                #if os(macOS)
                    .frame(maxWidth: .infinity, minHeight: size.size.height)
                #else
                    .frame(maxWidth: .infinity, alignment: .top)
                #endif
            }
            #if os(macOS)
                .background(Color(nsColor: .underPageBackgroundColor))
                .overlay(alignment: .bottomTrailing) { editButton.padding(16) }
            #else
                .safeAreaPadding(.bottom, bottomOverlayInset)
                .background(Color(uiColor: .systemGroupedBackground))
            #endif
        }
        .task(id: showsChats) {
            if showsChats && !access.isLocked(space) { _ = ohm?.activate() }
        }
    }

    private var editButton: some View {
        Button("Edit") { editing.toggle() }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .popover(isPresented: $editing) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Favorites", systemImage: "star", isOn: showsFavoritesBinding)
                    Toggle("Recently Closed Tabs", systemImage: "clock.arrow.circlepath", isOn: $showsClosed)
                    Toggle("Recent Chats", systemImage: "bubble.left.and.bubble.right", isOn: $showsChats)
                }
                .padding()
                .frame(width: 260)
                .presentationCompactAdaptation(.popover)
            }
    }

    // MARK: - Actions - Shortcuts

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
        Button(action: action) { content().modifier(BrowserStartPageCard()) }.buttonStyle(.plain)
    }
}

/// What everything to click on a start page lies on.
struct BrowserStartPageCard: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        // Half a one-line row, so that one is a capsule and a taller one keeps its corners.
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            #if os(macOS)
                .background(
                    Color(nsColor: colorScheme == .dark ? .quaternaryLabelColor : .controlBackgroundColor),
                    in: shape)
            #else
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            #endif
            .contentShape(shape)
    }
}
