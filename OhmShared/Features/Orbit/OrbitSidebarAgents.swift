import SwiftUI

/// The Space's chat list stays mounted beside a web page. Selection belongs to the full Agents tab.
struct OrbitSidebarAgents: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let browser: BrowserStore
    let spaceID: UUID
    var hostID: UUID?
    let selectedID: UUID?
    let open: (UUID) -> Void
    let start: () -> Void
    let perform: (AskChatAction, BrowserAskThread) -> Void
    var undo: (() -> Void)?

    @State private var expanded = true
    @State private var filtering = false
    @State private var query = ""
    @State private var hoveredID: UUID?
    @State private var renaming: BrowserAskThread?
    @State private var draft = ""
    @State private var deleting: BrowserAskThread?
    @State private var settledOpen = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var height: CGFloat { OrbitSidebarHeadingMetrics.height }
    private var filter: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var motion: Animation? { OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion) }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            if filtering {
                filterField
            } else {
                OrbitSidebarHeading(title: String(localized: "Agents"), expanded: $expanded) {
                    if let undo {
                        Button(String(localized: "Undo"), systemImage: "arrow.uturn.backward", action: undo)
                            .help(String(localized: "Undo"))
                    }
                    Button(String(localized: "Search Chats"), systemImage: "magnifyingglass") {
                        expanded = true
                        filtering = true
                    }
                    .help(String(localized: "Search Chats"))
                    Button(String(localized: "New Chat"), systemImage: "square.and.pencil") {
                        expanded = true
                        start()
                    }
                    .help(String(localized: "New Chat")).accessibilityIdentifier("orbit-ask-new-thread")
                }
            }
            if expanded {
                list(ask.sidebarChats(in: spaceID, host: hostID, matching: filter))
            }
        }
        .animation(motion, value: expanded)
        .alert(String(localized: "Rename Chat"), isPresented: .isPresent($renaming), presenting: renaming) { chat in
            TextField(String(localized: "Chat title"), text: $draft)
            Button(String(localized: "Save")) {
                if ask.isVisible(chat) { ask.renameThread(chat.id, to: draft) }
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            String(localized: "Delete Chat?"), isPresented: .isPresent($deleting), titleVisibility: .visible,
            presenting: deleting
        ) { chat in
            Button(String(localized: "Delete"), role: .destructive) { perform(.delete, chat) }
        } message: { chat in
            Text(String(localized: "“\(chat.title)” will be permanently deleted."))
        }
    }

    // MARK: - Actions - Filter

    private var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(String(localized: "Search Chats"), text: $query)
                .textFieldStyle(.plain).focused($focused)
                .onAppear { focused = true }
                #if os(macOS)
                    .onExitCommand(perform: dismissFilter)
                #else
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .onKeyPress(.escape) {
                        dismissFilter()
                        return .handled
                    }
                #endif
            Button(String(localized: "Cancel"), systemImage: "xmark.circle.fill", action: dismissFilter)
                .labelStyle(.iconOnly).foregroundStyle(.secondary)
                #if os(macOS)
                    .buttonStyle(BrowserFieldButtonStyle())
                #else
                    .buttonStyle(OrbitSidebarIconStyle())
                #endif
        }
        .padding(.leading, 10).padding(.horizontal, OrbitSidebarHeadingMetrics.inset)
        .frame(height: height)
    }

    private func dismissFilter() {
        focused = false
        filtering = false
        query = ""
    }

    // MARK: - Actions - Chats

    private func list(_ buckets: AskSessionStore.TriageBuckets) -> some View {
        let recent = buckets.pinned + buckets.working + buckets.active
        let settled = buckets.settled
        let showsDisclosure = filter.isEmpty && !settled.isEmpty
        let shown = settledOpen || !showsDisclosure ? settled : []
        let count = recent.count + shown.count + (showsDisclosure ? 1 : 0)
        let rows = filtering ? 5 : min(5, max(1, count))
        return ScrollViewReader { scroll in
            List {
                ForEach(recent) { row($0) }
                if showsDisclosure {
                    Button {
                        withAnimation(motion) {
                            settledOpen.toggle()
                            if settledOpen { scroll.scrollTo("settled", anchor: .top) }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: settledOpen ? "chevron.down" : "chevron.forward")
                                .font(.caption2.bold()).frame(width: 16)
                            Text(String(localized: "Settled"))
                            Spacer()
                            Text(settled.count, format: .number).monospacedDigit()
                        }
                        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10)
                        .frame(height: height).contentShape(.capsule)
                    }
                    .buttonStyle(OrbitFlyoutPressStyle()).id("settled")
                    .modifier(BareRow())
                }
                ForEach(shown) { row($0) }
                if count == 0 {
                    Text(filter.isEmpty ? String(localized: "No Chats") : String(localized: "No matching agents"))
                        .foregroundStyle(.secondary).padding(.leading, 10).frame(height: height)
                        .modifier(BareRow())
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, height)
            .onChange(of: selectedID, initial: true) { _, id in
                guard let id else { return }
                if settled.contains(where: { $0.id == id }) { settledOpen = true }
                scroll.scrollTo(id)
            }
            .onChange(of: filtering) { _, searching in
                if !searching, let selectedID { scroll.scrollTo(selectedID) }
            }
        }
        .frame(maxHeight: CGFloat(rows) * (height + 2))
    }

    private func row(_ chat: BrowserAskThread) -> some View {
        let status = ask.shellSummary(for: chat.id)?.lifecycleState ?? chat.lifecycleState
        let selected = selectedID == chat.id
        return Button {
            guard ask.isVisible(chat) else { return }
            dismissFilter()
            open(chat.id)
        } label: {
            HStack(spacing: 10) {
                Group {
                    if status.showsSpinner {
                        OrbitQuietProgressRing(size: 14)
                    } else if status == .needsInput {
                        Circle().fill(OhmStatusTone.warning.color).frame(width: 8, height: 8)
                    } else {
                        Image(systemName: chat.isPinned ? "pin.fill" : status.symbol ?? "bubble.left")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16).accessibilityLabel(status.title)
                Text(verbatim: chat.title.isEmpty ? String(localized: "New Chat") : chat.title)
                    .font(OrbitSidebarHeadingMetrics.font).fontWeight(selected ? .medium : .regular)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                TimelineView(.everyMinute) { time in
                    Text(verbatim: status.showsSpinner ? status.title : chat.shortRelativeTime(relativeTo: time.date))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).frame(height: height).contentShape(.capsule)
            .background {
                OrbitRowGround(
                    state: selected ? .selected : hoveredID == chat.id ? .hovered : .idle, radius: height / 2)
            }
        }
        .buttonStyle(OrbitFlyoutPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { over in
            if over { hoveredID = chat.id } else if hoveredID == chat.id { hoveredID = nil }
        }
        .askChatSwipes(for: chat, perform: act)
        .contextMenu {
            Group {
                ForEach(AskChatAction.allCases.filter { $0 != .delete }) { action in
                    AskChatActionButton(
                        action: action, chat: chat, perform: act,
                        settleBlocker: action == .settle ? status.settleBlocker : nil)
                }
                Divider()
                Button(String(localized: "Rename"), systemImage: "pencil") {
                    draft = chat.title
                    renaming = chat
                }
                AskChatSpaceMenu(chat: chat, ask: ask, browser: browser)
                AskChatMacMenu(chat: chat, ask: ask)
                AskChatActionButton(action: .delete, chat: chat, perform: act)
            }
            .labelStyle(.titleAndIcon)
        }
        .modifier(BareRow())
    }

    private func act(_ action: AskChatAction, _ chat: BrowserAskThread) {
        guard let chat = ask.visibleThread(chat.id) else { return }
        if action == .delete { deleting = chat } else { perform(action, chat) }
    }

    private struct BareRow: ViewModifier {
        func body(content: Content) -> some View {
            let inset = OrbitSidebarHeadingMetrics.inset
            content.listRowInsets(EdgeInsets(top: 1, leading: inset, bottom: 1, trailing: inset))
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
    }
}
