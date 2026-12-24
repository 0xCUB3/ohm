import SwiftUI

/// This Space's chats on every Mac, or on the one the person picked, beside
/// the chat on a wide iPad and in its place, until there is one, elsewhere.
struct OrbitMobileAskChatList: View {
    // MARK: - Types

    private enum Dialog: Equatable {
        case rename(BrowserAskThread)
        case delete(BrowserAskThread)

        var renaming: BrowserAskThread? {
            if case .rename(let chat) = self { return chat }
            return nil
        }

        var deleting: BrowserAskThread? {
            if case .delete(let chat) = self { return chat }
            return nil
        }
    }

    private struct RowKey: Equatable {
        let snapshot: OrbitAskSidebarRowSnapshot
        let showHost: Bool
        let isShown: Bool
        let isDeleting: Bool
        let isBeside: Bool
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the person searches a list with a title bar. One beside a chat
    /// has none, so it names itself and holds its own search.
    var isSearching: Binding<Bool>?

    @AppStorage("ohm.ask.workingShelfEnabled") private var shelvesWorking = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var showsSettled = false
    @AppStorage(OrbitAskFolderFilter.groupsKey) private var groupsByFolder = false
    private let closedFolders = OrbitAskClosedFolders()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var dialog: Dialog?
    @State private var newTitle = ""
    @State private var editedFolder: AskFolder?

    private var isBeside: Bool { isSearching == nil }
    private var folders: [AskFolderGroup] { model.askStore?.folderChoices(in: model.browser.shownSpace?.id) ?? [] }

    // MARK: - Body

    var body: some View {
        let ask = model.askStore
        let shelves = model.chats(matching: query, shelvesWorking: shelvesWorking)
        let shownChatID = model.shownChat?.id
        let showHost = model.pairedMacs.count > 1 && ask?.shownMac == nil
        let now = Date()
        List {
            section("Pinned", shelves.pinned, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now)
            if let ask, groupsByFolder, query.isEmpty, !folders.isEmpty {
                ForEach(ask.folderGroups(of: shelves.active + shelves.working)) {
                    folderSection($0, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now)
                }
            } else {
                section("Active", shelves.active, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now)
                section("Working", shelves.working, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now)
            }
            section(
                "Other Spaces", shelves.elsewhere, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now)
            if !shelves.settled.isEmpty {
                Section(isExpanded: query.isEmpty ? $showsSettled : .constant(true)) {
                    ForEach(shelves.settled) {
                        row($0, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now)
                    }
                } header: {
                    Text("Settled")
                }
                // Closed, it still shows the chat that is open.
                if !showsSettled, query.isEmpty,
                    let open = shelves.settled.first(where: { $0.id == shownChatID })
                {
                    row(open, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now)
                }
            }
        }
        .listStyle(.sidebar)
        .listSectionSpacing(.compact)
        .contentMargins(.horizontal, isBeside ? 12 : 0, for: .scrollContent)
        // What the person types filters at once. A chat that is settled, pinned or gone moves.
        .transaction(value: query) { $0.animation = nil }
        .animation(reduceMotion ? nil : .default, value: shelves.ids)
        .overlay {
            if shelves.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No Chats", systemImage: "bubble.left.and.text.bubble.right")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .modifier(OrbitMobileAskChatBar(model: model, query: $query, isSearching: isSearching))
        .alert(
            "Rename Chat",
            isPresented: Binding(get: { dialog?.renaming != nil }, set: { if !$0 { dialog = nil } }),
            presenting: dialog?.renaming
        ) { chat in
            TextField("Chat title", text: $newTitle)
            Button("Save") { model.askStore?.renameThread(chat.id, to: newTitle) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $editedFolder) { folder in
            if let ask = model.askStore { OrbitAskFolderSettings(folder, ask: ask) }
        }
        .onChange(of: model.presentation.surface == .locked) { _, isLocked in
            if isLocked { (dialog, editedFolder) = (nil, nil) }
        }
    }

    // MARK: - Actions - Rows

    @ViewBuilder
    private func section(
        _ title: LocalizedStringKey, _ chats: [BrowserAskThread], ask: AskSessionStore?, shownChatID: UUID?,
        showHost: Bool, now: Date
    ) -> some View {
        if !chats.isEmpty {
            Section(title) {
                ForEach(chats) { row($0, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now) }
            }
        }
    }

    private func folderSection(
        _ group: AskFolderGroup, ask: AskSessionStore, shownChatID: UUID?, showHost: Bool, now: Date
    ) -> some View {
        let isExpanded = closedFolders.isExpanded(group.id)
        return Section(isExpanded: isExpanded) {
            ForEach(group.chats) {
                row($0, ask: ask, shownChatID: shownChatID, showHost: showHost, now: now, group: group)
            }
        } header: {
            OrbitAskFolderHeader(
                ask: ask, group: group, isExpanded: isExpanded.wrappedValue, onNewChat: { model.startNewChat(in: $0) },
                onEdit: { editedFolder = $0 })
        }
    }

    @ViewBuilder
    private func row(
        _ chat: BrowserAskThread, ask: AskSessionStore?, shownChatID: UUID?, showHost: Bool, now: Date,
        group: AskFolderGroup? = nil
    ) -> some View {
        if let ask {
            let chatID = chat.id
            let snapshot = OrbitAskSidebarRowSnapshot.from(
                thread: chat, ask: ask, space: model.browser.otherSpace(of: chat, in: ask), group: group, now: now)
            let isShown = chatID == shownChatID
            let isDeleting = dialog?.deleting?.id == chatID
            let key = RowKey(
                snapshot: snapshot, showHost: showHost, isShown: isShown, isDeleting: isDeleting, isBeside: isBeside)
            OrbitMobileAskKeptRow(key: key) {
                Button {
                    model.openChat(ask.thread(chatID) ?? chat)
                    // The person came to read.
                    model.send(.focusChanged(false))
                } label: {
                    OrbitAskSidebarRowContent(snapshot: snapshot, showHost: showHost, isSelected: isShown)
                        .contentShape(.rect)
                }
                .tint(.primary)
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 12).fill(.fill.secondary.opacity(isShown ? 1 : 0))
                )
                .accessibilityAddTraits(isShown ? .isSelected : [])
                .askChatSwipes(for: chat) { action, _ in perform(action, ask.thread(chatID) ?? chat) }
                .confirmationDialog(
                    "Delete Chat?",
                    isPresented: Binding(get: { dialog?.deleting?.id == chatID }, set: { if !$0 { dialog = nil } }),
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { model.perform(.delete, on: ask.thread(chatID) ?? chat) }
                } message: {
                    Text("“\(snapshot.title)” will be permanently deleted.")
                }
                .contextMenu {
                    let current = ask.thread(chatID) ?? chat
                    OrbitMobileAskChatMenu(model: model, chat: current, opensNext: isBeside)
                    Divider()
                    Button("Rename", systemImage: "pencil") {
                        newTitle = current.title
                        dialog = .rename(current)
                    }
                    AskChatActionButton(action: .delete, chat: current) { action, _ in perform(action, current) }
                }
            }
            .equatable()
        }
    }

    private func perform(_ action: AskChatAction, _ chat: BrowserAskThread) {
        guard action != .delete else {
            dialog = .delete(chat)
            return
        }
        model.perform(action, on: chat, opensNext: isBeside)
    }
}

/// Leaves a chat row unchanged while its display snapshot and selection state match, like Mac's `OrbitAskKept`.
private struct OrbitMobileAskKeptRow<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content

    nonisolated static func == (left: Self, right: Self) -> Bool { left.key == right.key }

    var body: some View { content() }
}

/// The list's name, its folders and its search: in the title bar when it has
/// one, and in its own header otherwise.
private struct OrbitMobileAskChatBar: ViewModifier {
    let model: MobileBrowserRootModel
    @Binding var query: String
    let isSearching: Binding<Bool>?

    func body(content: Content) -> some View {
        if let isSearching {
            content
                .navigationTitle(model.chatListTitle)
                .toolbarTitleMenu {
                    if let ask = model.askStore, model.pairedMacs.count > 1 {
                        OrbitMobileAskMacPicker(ask: ask, macs: model.pairedMacs)
                    }
                }
                .toolbar {
                    if let ask = model.askStore {
                        let folders = ask.folderChoices(in: model.browser.shownSpace?.id)
                        if !folders.isEmpty {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                OrbitAskFolderFilter(ask: ask, choices: folders)
                            }
                        }
                    }
                }
                // At the top, since the prompt has the bottom.
                .searchable(
                    text: $query, isPresented: isSearching, placement: .navigationBarDrawer,
                    prompt: Text("Search Chats"))
        } else {
            content.safeAreaBar(edge: .top, spacing: 0) { OrbitMobileAskChatHeader(model: model, query: $query) }
        }
    }
}

/// Whose chats the list shows: every Mac's, or one's.
private struct OrbitMobileAskMacPicker: View {
    let ask: AskSessionStore
    let macs: [BrowserLinkedDevice]

    var body: some View {
        Picker("Mac", selection: Binding(get: { ask.shownMac?.id }, set: { ask.shownMacID = $0 })) {
            Label("All Macs", systemImage: "desktopcomputer.and.macbook").tag(UUID?.none)
            ForEach(macs) { mac in
                Label(
                    mac.isReachable ? mac.name : String(localized: "\(mac.name) (Offline)"),
                    systemImage: mac.isReachable ? mac.symbol : "wifi.slash"
                )
                .tag(Optional(mac.id))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        .labelStyle(.titleAndIcon)
    }
}

private struct OrbitMobileAskChatHeader: View {
    let model: MobileBrowserRootModel
    @Binding var query: String

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                if let ask = model.askStore, model.pairedMacs.count > 1 {
                    Menu {
                        OrbitMobileAskMacPicker(ask: ask, macs: model.pairedMacs)
                    } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: model.chatListTitle).font(.title2.bold()).lineLimit(1)
                            Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
                } else {
                    Text("Chats").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if let ask = model.askStore {
                    let folders = ask.folderChoices(in: model.browser.shownSpace?.id)
                    if !folders.isEmpty {
                        HStack(spacing: 0) {
                            OrbitAskFolderFilter(ask: ask, choices: folders).frame(width: 44, height: 44)
                        }
                        .font(.title3)
                    }
                }
                if model.shownChat != nil {
                    Button("New Chat", systemImage: "square.and.pencil") { model.startNewChat() }
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
            }
            .frame(minHeight: 44)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Chats", text: $query).autocorrectionDisabled()
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(.fill.tertiary, in: .capsule)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}

/// The chats, and the one that is open over them, as one page pushed over another. Going back leaves the chat for a
/// new one, which starts from the list.
struct OrbitMobileAskStack: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the person searches the chats, which leaves no room for a prompt.
    @Binding var isSearching: Bool
    /// The room the prompt takes at the bottom.
    let bottomInset: CGFloat
    /// Opens the chat from the address field in a tab of its own.
    var expand: (() -> Void)?

    private var path: Binding<[UUID]> {
        Binding(
            get: { model.openedChatID.map { [$0] } ?? [] },
            set: { if $0.isEmpty, model.openedChatID != nil { model.startNewChat() } })
    }

    // MARK: - Body

    var body: some View {
        NavigationStack(path: path) {
            page {
                if model.canChat {
                    OrbitMobileAskChatList(model: model, isSearching: $isSearching)
                } else {
                    OrbitMobileAskConversation(model: model, chatID: nil)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                page {
                    OrbitMobileAskConversation(model: model, chatID: id)
                        .navigationTitle(model.askStore?.thread(id)?.title ?? "")
                        .toolbar { menu(of: id) }
                }
            }
        }
    }

    // MARK: - Actions - Subviews

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        let background = Color(uiColor: .systemBackground)
        return content()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                LinearGradient(colors: [background.opacity(0), background], startPoint: .top, endPoint: .center)
                    .ignoresSafeArea(.container)
                    .frame(height: bottomInset)
                    .allowsHitTesting(false)
            }
            .containerBackground(background, for: .navigation)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let expand, model.canChat {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Open as Tab", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
                    }
                }
            }
    }

    @ToolbarContentBuilder
    private func menu(of id: UUID) -> some ToolbarContent {
        if let chat = model.askStore?.thread(id) {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") { OrbitMobileAskChatMenu(model: model, chat: chat, isOpen: true) }
            }
        }
    }
}

/// What can be done with a chat from its row or from its own toolbar.
struct OrbitMobileAskChatMenu: View {
    let model: MobileBrowserRootModel
    let chat: BrowserAskThread
    /// Whether it is the menu of the chat on screen, which can also be looked through and taken over.
    var isOpen = false
    /// Whether the list is beside the chat, which moves on to the next one when it is settled.
    var opensNext = false

    var body: some View {
        if let ask = model.askStore, ask.isVisible(chat) {
            if isOpen {
                Button("Find in Chat", systemImage: "magnifyingglass") { model.askFinder.isShown = true }
            }
            ForEach(AskChatAction.allCases.filter { $0 != .delete }) { action in
                AskChatActionButton(action: action, chat: chat) { model.perform($0, on: $1, opensNext: opensNext) }
            }
            if isOpen, chat.boundTabID != nil, chat.isRunning || chat.leaseHeldByUser {
                Button(
                    chat.leaseHeldByUser ? "Resume" : "Take Over",
                    systemImage: chat.leaseHeldByUser ? "play.circle" : "hand.raised"
                ) {
                    if chat.leaseHeldByUser { ask.handBack(chat.id) } else { ask.takeOver(chat.id) }
                }
            }
            AskChatSpaceMenu(chat: chat, ask: ask, browser: model.browser)
            AskChatMacMenu(chat: chat, ask: ask)
        }
    }
}
