import SwiftUI

/// This Space's chats: in an iPad's sidebar or under the chat's title, beside the chat on a wide iPhone, and pushed
/// beneath it elsewhere.
struct OrbitMobileAskChatList: View {
    // MARK: - Types

    private enum Dialog: Equatable {
        case rename(BrowserAskThread)
        case delete(BrowserAskThread)

        var renaming: BrowserAskThread? { if case .rename(let chat) = self { chat } else { nil } }
        var deleting: BrowserAskThread? { if case .delete(let chat) = self { chat } else { nil } }
    }

    private struct RowContext {
        let ask: AskSessionStore?
        let shownChatID: UUID?
        let showHost: Bool
        let now: Date
    }

    private struct RowKey: Equatable {
        let snapshot: OrbitAskSidebarRowSnapshot
        let showHost: Bool
        let isShown: Bool
        let isDeleting: Bool
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether it is a page of its own, rather than beside a chat or over one.
    var isPage = false
    /// Puts away what the list is in once the person has picked a chat or a new one.
    var onChoose: () -> Void = {}

    @AppStorage("ohm.ask.workingShelfEnabled") private var shelvesWorking = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var showsSettled = false
    @AppStorage(OrbitAskFolderFilter.groupsKey) private var groupsByFolder = false
    private let closedFolders = OrbitAskClosedFolders()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var isSearching = false
    @State private var dialog: Dialog?
    @State private var newTitle = ""
    @State private var editedFolder: AskFolder?

    /// Whether it is an iPad's list, in the sidebar or a popover, whose rows are as wide as a tab's.
    private var isInSidebar: Bool { !isPage && UIDevice.current.userInterfaceIdiom == .pad }
    private var folders: [AskFolderGroup] { model.askStore?.folderChoices(in: model.browser.shownSpace?.id) ?? [] }

    // MARK: - Body

    var body: some View {
        let shelves = model.chats(matching: query, shelvesWorking: shelvesWorking)
        let hasChats = !query.isEmpty || !shelves.isEmpty
        let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60)
        let ctx = RowContext(
            ask: model.askStore, shownChatID: model.shownChat?.id,
            showHost: model.pairedMacs.count > 1 && model.askStore?.shownMac == nil, now: now)
        List {
            section("Pinned", shelves.pinned, ctx)
            if let ask = ctx.ask, groupsByFolder, query.isEmpty, !folders.isEmpty {
                ForEach(ask.folderGroups(of: shelves.active + shelves.working)) { folderSection($0, ask: ask, ctx) }
            } else {
                section("Active", shelves.active, ctx)
                section("Working", shelves.working, ctx)
            }
            section("Other Spaces", shelves.elsewhere, ctx)
            if !shelves.settled.isEmpty {
                Section(isExpanded: query.isEmpty ? $showsSettled : .constant(true)) {
                    ForEach(shelves.settled) { row($0, ctx) }
                } header: {
                    HStack(spacing: 5) {
                        Text("Settled")
                        if !showsSettled, query.isEmpty {
                            Text(shelves.settled.count, format: .number)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !showsSettled, query.isEmpty, let open = shelves.settled.first(where: { $0.id == ctx.shownChatID }) {
                    row(open, ctx)
                }
            }
        }
        .listStyle(.sidebar).listSectionSpacing(.compact)
        .contentMargins(.horizontal, isPage ? 0 : 12, for: .scrollContent)
        .transaction(value: query) { $0.animation = nil }
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: shelves.ids)
        .overlay {
            if shelves.isEmpty, query.isEmpty {
                ContentUnavailableView("No Chats", systemImage: "bubble.left.and.text.bubble.right")
            } else if shelves.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .scrollDismissesKeyboard(.interactively).scrollContentBackground(.hidden)
        .modifier(
            OrbitMobileAskChatBar(
                model: model, isPage: isPage, query: $query, isSearching: $isSearching, hasChats: hasChats,
                onChoose: onChoose)
        )
        .alert(
            "Rename Chat",
            isPresented: Binding(get: { dialog?.renaming != nil }, set: { if !$0 { dialog = nil } }),
            presenting: dialog?.renaming
        ) { chat in
            let canSave = !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            TextField("Chat title", text: $newTitle)
                .submitLabel(.done)
                .onSubmit {
                    guard canSave else { return }
                    model.askStore?.renameThread(chat.id, to: newTitle)
                    dialog = nil
                }
            Button("Save") { model.askStore?.renameThread(chat.id, to: newTitle) }
                .disabled(!canSave)
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $editedFolder) { if let ask = model.askStore { OrbitAskFolderSettings($0, ask: ask) } }
        .onChange(of: model.presentation.surface == .locked) { _, locked in
            if locked { (dialog, editedFolder) = (nil, nil) }
        }
    }

    // MARK: - Actions - Rows

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ chats: [BrowserAskThread], _ ctx: RowContext) -> some View {
        if !chats.isEmpty {
            Section(title) { ForEach(chats) { row($0, ctx) } }
        }
    }

    private func folderSection(_ group: AskFolderGroup, ask: AskSessionStore, _ ctx: RowContext) -> some View {
        let isExpanded = closedFolders.isExpanded(group.id)
        return Section(isExpanded: isExpanded) {
            ForEach(group.chats) { row($0, ctx, group: group) }
        } header: {
            OrbitAskFolderHeader(
                ask: ask, group: group, isExpanded: isExpanded.wrappedValue,
                onNewChat: {
                    onChoose()
                    model.startNewChat(in: $0)
                }, onEdit: { editedFolder = $0 })
        }
    }

    @ViewBuilder
    private func row(_ chat: BrowserAskThread, _ ctx: RowContext, group: AskFolderGroup? = nil) -> some View {
        if let ask = ctx.ask {
            let chatID = chat.id
            let snapshot = OrbitAskSidebarRowSnapshot.from(
                thread: chat, ask: ask, space: model.browser.otherSpace(of: chat, in: ask), group: group, now: ctx.now)
            let isShown = chatID == ctx.shownChatID
            let ground = OrbitRowGround(state: isShown ? .selected : .idle)
            let key = RowKey(
                snapshot: snapshot, showHost: ctx.showHost, isShown: isShown,
                isDeleting: dialog?.deleting?.id == chatID)
            OrbitMobileAskKeptRow(key: key) {
                Button {
                    onChoose()
                    model.showAsk(.chat(chatID))
                } label: {
                    OrbitAskSidebarRowContent(snapshot: snapshot, showHost: ctx.showHost, isSelected: isShown)
                        .contentShape(.rect)
                }
                .tint(.primary)
                .listRowBackground(ground)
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
                    Group {
                        let current = ask.thread(chatID) ?? chat
                        OrbitMobileAskChatMenu(model: model, chat: current)
                        Divider()
                        Button("Rename", systemImage: "pencil") {
                            newTitle = current.title
                            dialog = .rename(current)
                        }
                        AskChatActionButton(action: .delete, chat: current) { action, _ in perform(action, current) }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
            .equatable()
            // Set inside the equatable view, neither of these reaches the list.
            .listRowInsets(isInSidebar ? EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10) : nil)
            .listRowBackground(isInSidebar ? ground : nil)
        }
    }

    private func perform(_ action: AskChatAction, _ chat: BrowserAskThread) {
        if action == .delete { dialog = .delete(chat) } else { model.perform(action, on: chat) }
    }
}

private struct OrbitMobileAskKeptRow<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content
    nonisolated static func == (left: Self, right: Self) -> Bool { left.key == right.key }
    var body: some View { content() }
}

private struct OrbitMobileAskChatBar: ViewModifier {
    let model: MobileBrowserRootModel
    let isPage: Bool
    @Binding var query: String
    @Binding var isSearching: Bool
    let hasChats: Bool
    let onChoose: () -> Void

    func body(content: Content) -> some View {
        if isPage {
            let base =
                content
                .navigationTitle(model.chatListTitle)
                .toolbarTitleMenu {
                    if let ask = model.askStore, model.pairedMacs.count > 1 {
                        OrbitMobileAskMacPicker(ask: ask, macs: model.pairedMacs)
                    }
                }
                .toolbar {
                    if let ask = model.askStore,
                        case let folders = ask.folderChoices(in: model.browser.shownSpace?.id), !folders.isEmpty
                    {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            OrbitAskFolderFilter(ask: ask, choices: folders)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New Chat", systemImage: "square.and.pencil") { model.goTo(.new) }.tint(.primary)
                    }
                    OrbitMobileAskCloseItem(model: model)
                }
            if hasChats || isSearching || !query.isEmpty {
                base.searchable(
                    text: $query, isPresented: $isSearching, placement: .navigationBarDrawer,
                    prompt: Text("Search Chats"))
            } else {
                base
            }
        } else {
            content.safeAreaBar(edge: .top, spacing: 0) {
                if UIDevice.current.userInterfaceIdiom == .pad {
                    OrbitIPadAskChatHeader(model: model, query: $query, hasChats: hasChats, onChoose: onChoose)
                } else {
                    OrbitMobileAskChatHeader(model: model, query: $query, hasChats: hasChats)
                }
            }
        }
    }
}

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
                ).tag(Optional(mac.id))
            }
        }
        .pickerStyle(.inline).labelsHidden().labelStyle(.titleAndIcon)
    }
}

private struct OrbitMobileAskChatHeader: View {
    let model: MobileBrowserRootModel
    @Binding var query: String
    let hasChats: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                if let ask = model.askStore, model.pairedMacs.count > 1 {
                    Menu {
                        OrbitMobileAskMacPicker(ask: ask, macs: model.pairedMacs)
                            .labelStyle(.titleAndIcon)
                    } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: model.chatListTitle).font(.title2.bold()).lineLimit(1)
                            Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(.isHeader)
                } else {
                    Text("Chats").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if let ask = model.askStore,
                    case let folders = ask.folderChoices(in: model.browser.shownSpace?.id), !folders.isEmpty
                {
                    HStack(spacing: 0) { OrbitAskFolderFilter(ask: ask, choices: folders).frame(width: 44, height: 44) }
                        .font(.title3)
                }
                if model.presentation.conversation?.place != .new {
                    Button("New Chat", systemImage: "square.and.pencil") { model.goTo(.new) }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(.circle)
                        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
                }
            }
            .frame(minHeight: 44)
            if hasChats || !query.isEmpty {
                OrbitMobileAskSearchField(query: $query)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }
}

/// What leads an iPad's list of chats, as New Tab leads its tabs: a new chat, and a search of them.
private struct OrbitIPadAskChatHeader: View {
    let model: MobileBrowserRootModel
    @Binding var query: String
    let hasChats: Bool
    let onChoose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                OrbitIPadNewItemRow(title: "New Chat", symbol: "square.and.pencil") {
                    onChoose()
                    model.goTo(.new)
                }
                Group {
                    if let ask = model.askStore, model.pairedMacs.count > 1 {
                        Menu(model.chatListTitle, systemImage: "desktopcomputer") {
                            OrbitMobileAskMacPicker(ask: ask, macs: model.pairedMacs).labelStyle(.titleAndIcon)
                        }
                        .labelStyle(.iconOnly)
                    }
                    if let ask = model.askStore,
                        case let folders = ask.folderChoices(in: model.browser.shownSpace?.id), !folders.isEmpty
                    {
                        OrbitAskFolderFilter(ask: ask, choices: folders)
                    }
                }
                .frame(width: 44, height: 44)
            }
            if hasChats || !query.isEmpty {
                OrbitMobileAskSearchField(
                    query: $query, fill: AnyShapeStyle(OrbitMobileTokens.fieldFill(for: colorScheme)))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }
}

private struct OrbitMobileAskSearchField: View {
    @Binding var query: String
    var fill = AnyShapeStyle(.fill.tertiary)

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search Chats", text: $query).autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, query.isEmpty ? 12 : 4)
        .frame(height: 36)
        .background(fill, in: .capsule)
    }
}

struct OrbitMobileAskChatMenu: View {
    let model: MobileBrowserRootModel
    let chat: BrowserAskThread
    var isOpen = false

    var body: some View {
        if let ask = model.askStore, ask.isVisible(chat) {
            Group {
                if isOpen { Button("Find in Chat", systemImage: "magnifyingglass") { model.askFinder.isShown = true } }
                ForEach(AskChatAction.allCases.filter { $0 != .delete }) { action in
                    AskChatActionButton(action: action, chat: chat) { model.perform($0, on: $1) }
                }
                if isOpen, chat.boundTabID != nil, chat.isRunning || chat.leaseHeldByUser {
                    let held = chat.leaseHeldByUser
                    Button(held ? "Resume" : "Take Over", systemImage: held ? "play.circle" : "hand.raised") {
                        if held { ask.handBack(chat.id) } else { ask.takeOver(chat.id) }
                    }
                }
                AskChatSpaceMenu(chat: chat, ask: ask, browser: model.browser)
                AskChatMacMenu(chat: chat, ask: ask)
            }
            .labelStyle(.titleAndIcon)
        }
    }
}
