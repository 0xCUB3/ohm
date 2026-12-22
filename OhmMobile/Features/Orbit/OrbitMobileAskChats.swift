import SwiftUI

/// This Space's chats, beside the chat on a wide iPad and in a sheet
/// elsewhere.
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

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the list names itself and holds its own search, beside a chat
    /// rather than in a sheet with a title bar.
    var showsHeader = false

    @AppStorage("ohm.ask.workingShelfEnabled") private var shelvesWorking = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var showsDone = false
    @State private var query = ""
    @State private var dialog: Dialog?
    @State private var newTitle = ""

    // MARK: - Body

    var body: some View {
        let shelves = model.chats(matching: query, shelvesWorking: shelvesWorking)
        List {
            section("Pinned", shelves.pinned)
            section("Active", shelves.active)
            section("Working", shelves.working)
            if !shelves.settled.isEmpty {
                Section(isExpanded: query.isEmpty ? $showsDone : .constant(true)) {
                    ForEach(shelves.settled, content: row)
                } header: {
                    Text("Done")
                }
            }
        }
        .listStyle(.sidebar)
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
        .modifier(OrbitMobileAskChatSearch(query: $query, header: showsHeader ? header : nil))
        .confirmationDialog(
            "Delete Chat?",
            isPresented: Binding(get: { dialog?.deleting != nil }, set: { if !$0 { dialog = nil } }),
            titleVisibility: .visible,
            presenting: dialog?.deleting
        ) { chat in
            Button("Delete", role: .destructive) { delete(chat) }
        } message: { chat in
            Text("“\(chat.title)” will be permanently deleted.")
        }
        .alert(
            "Rename Chat",
            isPresented: Binding(get: { dialog?.renaming != nil }, set: { if !$0 { dialog = nil } }),
            presenting: dialog?.renaming
        ) { chat in
            TextField("Chat title", text: $newTitle)
            Button("Save") { if model.offers(chat) { model.askStore?.renameThread(chat.id, to: newTitle) } }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.presentation.surface == .locked) { _, isLocked in
            if isLocked { dialog = nil }
        }
    }

    private var header: OrbitMobileAskChatHeader { OrbitMobileAskChatHeader(model: model, query: $query) }

    // MARK: - Actions - Rows

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ chats: [BrowserAskThread]) -> some View {
        if !chats.isEmpty {
            Section(title) { ForEach(chats, content: row) }
        }
    }

    @ViewBuilder
    private func row(_ chat: BrowserAskThread) -> some View {
        if let ask = model.askStore {
            let snapshot = OrbitAskSidebarRowSnapshot.from(thread: chat, ask: ask)
            let isShown = chat.id == model.shownChat?.id
            Button {
                model.openChat(chat)
            } label: {
                OrbitMobileAskChatRow(snapshot: snapshot, showsMac: model.pairedMacs.count > 1)
            }
            .tint(.primary)
            .listRowBackground(isShown ? Color(uiColor: .secondarySystemFill) : nil)
            .accessibilityAddTraits(isShown ? .isSelected : [])
            .swipeActions(edge: .leading) {
                if chat.canSettle || chat.isSettled {
                    Button(
                        chat.isSettled ? "Reopen" : "Done",
                        systemImage: chat.isSettled ? "arrow.uturn.backward" : "checkmark"
                    ) { model.toggleDone(chat) }
                    .tint(.gray)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Delete", systemImage: "trash", role: .destructive) { dialog = .delete(chat) }
            }
            .contextMenu {
                OrbitMobileAskChatMenu(model: model, chat: chat)
                Divider()
                Button("Rename", systemImage: "pencil") {
                    newTitle = chat.title
                    dialog = .rename(chat)
                }
                Button("Delete…", systemImage: "trash", role: .destructive) { dialog = .delete(chat) }
            }
        }
    }

    private func delete(_ chat: BrowserAskThread) {
        guard model.offers(chat) else { return }
        model.askStore?.deleteThread(chat.id)
        model.reconcileChat()
    }
}

/// Search in the title bar when the list has one, and in its own header
/// otherwise.
private struct OrbitMobileAskChatSearch: ViewModifier {
    @Binding var query: String
    let header: OrbitMobileAskChatHeader?

    func body(content: Content) -> some View {
        if let header {
            content.safeAreaBar(edge: .top, spacing: 0) { header }
        } else {
            content.searchable(text: $query, prompt: Text("Search Chats"))
        }
    }
}

private struct OrbitMobileAskChatHeader: View {
    let model: MobileBrowserRootModel
    @Binding var query: String

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Chats").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("New Chat", systemImage: "square.and.pencil") { model.send(.newThread) }
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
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

/// The chats in a sheet, over the chat they lead to.
struct OrbitMobileAskChatSheet: View {
    let model: MobileBrowserRootModel

    var body: some View {
        NavigationStack {
            OrbitMobileAskChatList(model: model)
                .navigationTitle("Chats")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("New Chat", systemImage: "square.and.pencil") { model.send(.newThread) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", systemImage: "checkmark") { model.send(.dismissed(.threads)) }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

/// What can be done with a chat from its row or from its own toolbar.
struct OrbitMobileAskChatMenu: View {
    let model: MobileBrowserRootModel
    let chat: BrowserAskThread
    var offersTakeOver = false

    var body: some View {
        if model.offers(chat), let ask = model.askStore {
            if chat.canSettle || chat.isSettled {
                Button(
                    chat.isSettled ? "Reopen" : "Mark as Done",
                    systemImage: chat.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                ) { model.toggleDone(chat) }
            }
            Button(chat.isPinned ? "Unpin" : "Pin", systemImage: chat.isPinned ? "pin.slash" : "pin") {
                ask.togglePin(chat.id)
            }
            if chat.hasCompletedRun {
                Button("Mark Unread", systemImage: "circle.badge") { ask.markUnread(chat.id) }
            }
            if offersTakeOver, chat.boundTabID != nil, chat.isRunning || chat.leaseHeldByUser {
                Button(
                    chat.leaseHeldByUser ? "Resume" : "Take Over",
                    systemImage: chat.leaseHeldByUser ? "play.circle" : "hand.raised"
                ) {
                    if chat.leaseHeldByUser { ask.handBack(chat.id) } else { ask.takeOver(chat.id) }
                }
            }
        }
    }
}

private struct OrbitMobileAskChatRow: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showsMac: Bool

    private var details: String {
        [
            snapshot.status.surfacesInShellStatus ? snapshot.status.title : nil,
            snapshot.contextLabel,
            showsMac ? snapshot.hostName : nil,
        ]
        .compactMap { $0?.isEmpty == false ? $0 : nil }
        .joined(separator: " · ")
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 12) {
            OrbitProviderIcon(
                providerID: snapshot.providerID, fallbackSymbol: snapshot.providerSymbol, size: 20,
                muted: snapshot.isSettled)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: snapshot.title).lineLimit(1)
                if !details.isEmpty {
                    Text(verbatim: details)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: snapshot.relativeTime)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
    }
}
