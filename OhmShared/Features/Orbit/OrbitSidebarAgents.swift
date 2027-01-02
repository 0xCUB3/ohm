import SwiftUI

/// The Space's chat list stays mounted beside a web page. Selection belongs to the full Agents tab.
struct OrbitSidebarAgents: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let browser: BrowserStore
    let spaceID: UUID
    @Binding var filtering: Bool
    let selectedID: UUID?
    let open: (UUID) -> Void
    let start: () -> Void
    let perform: (AskChatAction, BrowserAskThread) -> Void

    @State private var expanded = true
    @State private var query = ""
    @State private var hoveredID: UUID?
    @State private var renaming: UUID?
    @State private var draft = ""
    @State private var deleting: UUID?
    @State private var settledOpen = false
    @FocusState private var focused: Bool
    @Environment(\.sidebarChatReservation) private var reservation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsHost: Bool {
        #if os(iOS)
            ask.deviceLink.pairedMacs.count > 1
        #else
            true
        #endif
    }

    private var height: CGFloat { OrbitSidebarHeadingMetrics.height }
    private var filter: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var motion: Animation? { OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion) }

    // MARK: - Body

    var body: some View {
        let buckets = expanded ? ask.sidebarChats(in: spaceID, matching: filter) : .init()
        VStack(spacing: 0) {
            if filtering {
                filterField(buckets)
            } else {
                OrbitSidebarHeading(title: AgentTerminology.shared.title, expanded: $expanded) {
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
            if expanded { list(buckets) }
        }
        .animation(motion, value: expanded)
        .onChange(of: filtering) { _, active in
            if !active {
                focused = false
                query = ""
            }
        }
        .onChange(of: renaming.flatMap(currentChat)?.id) { _, id in
            if id == nil {
                renaming = nil
                draft = ""
            }
        }
        .onChange(of: deleting.flatMap(currentChat)?.id) { _, id in
            if id == nil { deleting = nil }
        }
        .alert(String(localized: "Rename Chat"), isPresented: .isPresent($renaming), presenting: renaming) { id in
            TextField(String(localized: "Chat title"), text: $draft)
            Button(String(localized: "Save")) {
                if currentChat(id) != nil { ask.renameThread(id, to: draft) }
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            String(localized: "Delete Chat?"), isPresented: .isPresent($deleting), titleVisibility: .visible,
            presenting: deleting
        ) { id in
            Button(String(localized: "Delete"), role: .destructive) {
                if let chat = currentChat(id) { perform(.delete, chat) }
            }
        } message: { id in
            if let chat = currentChat(id) {
                Text(String(localized: "“\(chat.title)” will be permanently deleted."))
            }
        }
    }

    // MARK: - Actions - Filter

    private func filterField(_ buckets: AskSessionStore.TriageBuckets) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(String(localized: "Search Chats"), text: $query)
                .textFieldStyle(.plain).focused($focused)
                .onAppear { focused = true }
                .onSubmit {
                    let first = buckets.pinned.first ?? buckets.working.first ?? buckets.active.first
                    if let chat = first ?? (filter.isEmpty && !settledOpen ? nil : buckets.settled.first) {
                        select(chat.id)
                    }
                }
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

    /// Resolve again after a dialog or menu. A chat can move, disappear, or touch a newly locked Space.
    private func currentChat(_ id: UUID) -> BrowserAskThread? {
        guard browser.shownSpace?.id == spaceID, !browser.isPrivateBrowsing, OhmAIFeatures.shared.isEnabled,
            let chat = ask.visibleThreadMetadata(id), ask.spaceID(of: chat) == spaceID,
            chat.isListedChat, !chat.isArchived, !chat.isEphemeralOffload
        else { return nil }
        return chat
    }

    private func select(_ id: UUID) {
        guard currentChat(id) != nil else { return }
        dismissFilter()
        open(id)
    }

    private func list(_ buckets: AskSessionStore.TriageBuckets) -> some View {
        let recent = buckets.pinned + buckets.working + buckets.active
        let settled = buckets.settled
        let showsDisclosure = filter.isEmpty && !settled.isEmpty
        let shown = settledOpen || !showsDisclosure ? settled : []
        let count = recent.count + shown.count + (showsDisclosure ? 1 : 0)
        // Tabs get their natural height after reserving up to five rows. Results fill the rest.
        let reservedRows = filtering ? 5 : min(5, max(1, count))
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
                    Text(filter.isEmpty ? String(localized: "No Chats") : String(localized: "No matching chats"))
                        .foregroundStyle(.secondary).padding(.leading, 10).frame(height: height)
                        .modifier(BareRow())
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
            #else
                // AppKit reserves one extra point on the trailing side of a plain list.
                .padding(.trailing, -1)
            #endif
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
        .frame(minHeight: min(reservation, CGFloat(reservedRows) * (height + 2)), maxHeight: .infinity)
    }

    private func row(_ chat: BrowserAskThread) -> some View {
        let status = ask.shellSummary(for: chat.id)?.lifecycleState ?? chat.lifecycleState
        let blocker = ask.settleBlocker(for: chat.id, status: status)
        let selected = selectedID == chat.id
        let hovered = hoveredID == chat.id
        return Button {
            select(chat.id)
        } label: {
            HStack(spacing: 10) {
                Group {
                    if status.showsSpinner {
                        OrbitQuietProgressRing(size: 14)
                    } else if status == .needsInput {
                        Circle().fill(OhmStatusTone.warning.color).frame(width: 8, height: 8)
                    } else if status == .failed {
                        OrbitAskStatusMark(state: status)
                    } else if status == .unreadDone {
                        Circle().fill(.blue).frame(width: 8, height: 8)
                    } else {
                        Image(systemName: status.symbol ?? "bubble.left").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16).accessibilityLabel(status.title)
                Text(verbatim: chat.title.isEmpty ? String(localized: "New Chat") : chat.title)
                    .font(OrbitSidebarHeadingMetrics.font).fontWeight(selected ? .medium : .regular)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if chat.isPinned {
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                        .accessibilityLabel(String(localized: "Pinned"))
                }
                HStack(spacing: 10) {
                    if let host = chat.hostDeviceID, showsHost {
                        let name = ask.hostName(for: host)
                        Image(systemName: "desktopcomputer").font(.caption).foregroundStyle(.secondary)
                            .help(name).accessibilityLabel(name)
                    }
                    TimelineView(.everyMinute) { time in
                        Text(
                            verbatim: status.showsSpinner ? status.title : chat.shortRelativeTime(relativeTo: time.date)
                        )
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                #if os(macOS)
                    .opacity(hovered ? 0 : 1)
                #endif
            }
            .padding(.horizontal, 10).frame(height: height).contentShape(.capsule)
            .background {
                OrbitRowGround(
                    state: selected ? .selected : hovered ? .hovered : .idle, radius: height / 2)
            }
        }
        .buttonStyle(OrbitFlyoutPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        #if os(macOS)
            .overlay(alignment: .trailing) {
                if hovered {
                    AskChatActionButton.settle(chat, settleBlocker: blocker, perform: act).frame(width: height)
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: hovered)
        #endif
        .onHover { over in
            if over { hoveredID = chat.id } else if hoveredID == chat.id { hoveredID = nil }
        }
        #if os(iOS)
            .askChatSwipes(for: chat, settleBlocker: blocker, perform: act)
        #endif
        .contextMenu {
            Group {
                ForEach(AskChatAction.allCases.filter { $0 != .delete }) { action in
                    AskChatActionButton(
                        action: action, chat: chat, perform: act, settleBlocker: blocker)
                }
                Divider()
                Button(String(localized: "Rename"), systemImage: "pencil") {
                    guard let current = currentChat(chat.id) else { return }
                    draft = current.title
                    renaming = current.id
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
        guard let current = currentChat(chat.id) else { return }
        if action == .delete {
            deleting = current.id
        } else if let visible = ask.visibleThread(current.id) {
            perform(action, visible)
        }
    }

    private struct BareRow: ViewModifier {
        func body(content: Content) -> some View {
            #if os(macOS)
                // The plain list already supplies the same horizontal margin as the tab stack.
                let inset: CGFloat = 0
            #else
                let inset = OrbitSidebarHeadingMetrics.inset
            #endif
            content.listRowInsets(EdgeInsets(top: 1, leading: inset, bottom: 1, trailing: inset))
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
    }
}
