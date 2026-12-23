import SwiftUI

/// The chat this Space shows: its turns, or why there are none yet. The Ask
/// tab and the address field both show this one.
struct OrbitMobileAskConversation: View {
    // MARK: - Static Variables

    static let readingWidth: CGFloat = 736

    // MARK: - Variables

    let model: MobileBrowserRootModel

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var surfaceID = UUID()
    /// The size of what is read, which follows the person's text size.
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }
    private var margin: CGFloat { horizontalSizeClass == .regular ? 24 : 16 }

    /// The chat being read, which clears its unread mark.
    private var viewedID: UUID? {
        scenePhase == .active && model.presentation.sheet == nil ? model.shownChat?.id : nil
    }

    /// The Mac whose models the prompt bar shows, while the app is in front.
    private var shownMacID: UUID? { scenePhase == .active && ask != nil ? model.askMac?.id : nil }

    // MARK: - Body

    var body: some View {
        Group {
            if model.browser.isPrivateBrowsing {
                ContentUnavailableView(
                    "Ask Unavailable", systemImage: "hand.raised",
                    description: Text("Ask isn’t available in Private Browsing."))
            } else if ohm?.intelligence != nil, model.pairedMacs.isEmpty {
                pairingPrompt
            } else if let chat = model.shownChat, !chat.turns.isEmpty, let ask {
                transcript(of: chat, in: ask)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { ohm?.activate() }
        .task(id: model.shownChat?.id) {
            guard let id = model.shownChat?.id else { return }
            await ask?.loadTurns(of: id)
            await ask?.refreshMemoryReceipts(in: id)
        }
        .task(id: shownMacID) {
            if let shownMacID { await ask?.keepRemoteProvidersFresh(for: shownMacID) }
        }
        .onChange(of: viewedID, initial: true) { _, id in ask?.setViewedThread(id, forSurface: surfaceID) }
        .onDisappear { ask?.setViewedThread(nil, forSurface: surfaceID) }
    }

    // MARK: - Actions - Subviews

    private var pairingPrompt: some View {
        ContentUnavailableView {
            Label("Connect a Mac for Ask", systemImage: "desktopcomputer")
        } description: {
            Text("Pair a Mac running Ohm in Settings → Devices to ask about pages and projects.")
        } actions: {
            Button("Open Devices Settings") { model.openSettings(section: .devices) }
                .buttonStyle(.glass)
        }
    }

    private func transcript(of chat: BrowserAskThread, in ask: AskSessionStore) -> some View {
        OrbitAskTranscriptScrollView(
            scrollIdentity: chat.id,
            isRunning: chat.isRunning,
            bottomInset: 12,
            scrollToBottomTrigger: chat.turns.count,
            finder: model.askFinder,
            quoting: model.askQuoting,
            turnIDs: chat.turns.map(\.id)
        ) { first in
            VStack(alignment: .leading, spacing: 20) {
                ForEach(Array(chat.turns.enumerated().dropFirst(first)), id: \.element.id) { index, turn in
                    VStack(alignment: .leading, spacing: 14) {
                        if index > 0,
                            let handoff = OrbitAskHandoffRow.transition(
                                from: chat.turns[index - 1], to: turn,
                                fallbackProviderID: chat.providerID
                                    ?? ask.defaultSelection(for: chat.hostDeviceID).providerID,
                                ask: ask)
                        {
                            handoff
                        }
                        OrbitAskTurnView(
                            turn: turn,
                            thread: chat,
                            ask: ask,
                            found: model.askFinder.found(in: turn),
                            isCompact: horizontalSizeClass != .regular,
                            bodyFontSize: bodySize,
                            onEditAndResend: { model.send(.typedPrompt($0)) },
                            onOpenSettings: { model.openSettings(section: .devices) },
                            onOpenLink: { model.openLink($0, from: $1) }
                        )
                    }
                    .id(turn.id)
                }
                OrbitAskHandoffRow.pendingTransition(for: chat, ask: ask)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: Self.readingWidth, alignment: .leading)
            .padding(.horizontal, margin)
            .frame(maxWidth: .infinity)
            .environment(\.orbitAskQuoting, model.askQuoting)
        }
        .onChange(of: chat.id, initial: true) {
            model.askQuoting.open(chat.id, in: ask)
            model.askQuoting.lose = {
                model.pages.notices.show(
                    BrowserNotice(
                        message: String(localized: "The quoted words have changed"), systemImage: "text.quote"))
            }
        }
        .onChange(of: model.askQuoting.sends) { model.sendPrompt() }
        .scrollDismissesKeyboard(.interactively)
        .modifier(OrbitAskFinding(finder: model.askFinder, turns: chat.turns))
    }
}

/// The buttons over a chat, in the groups Safari's own toolbars use.
struct OrbitMobileAskToolbar: ToolbarContent {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the chat list sits beside the chat, which leaves nothing to
    /// open it.
    var showsChatsBeside = false
    /// Opens the chat from the address field in a tab of its own.
    var expand: (() -> Void)?

    // MARK: - Body

    var body: some ToolbarContent {
        if !showsChatsBeside {
            ToolbarItem(placement: .topBarLeading) {
                Button("Chats", systemImage: "list.bullet") { model.send(.present(.threads)) }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("New Chat", systemImage: "square.and.pencil") { model.startNewChat() }
                .disabled(model.shownChat == nil)
            if let expand {
                Button("Open as Tab", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
            } else if let chat = model.shownChat {
                Menu {
                    OrbitMobileAskChatMenu(model: model, chat: chat, isOpen: true)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
    }
}
