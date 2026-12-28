import SwiftUI

/// Ask in a tab of its own, or in one pane of a split.
struct OrbitMobileAskView: View {
    // MARK: - Static Variables

    private static let besideMinimumWidth: CGFloat = 720

    // MARK: - Variables

    let model: MobileBrowserRootModel
    var bottomOverlayInset: CGFloat = 0
    var onComposerFocus: (() -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSearching = false
    @State private var showsChatList = false
    @State private var composerHeight: CGFloat = 0
    @State private var scratchpadStore = OrbitAskScratchpadStore.shared

    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var composerScratchpadKey: OrbitAskScratchpadStore.Key {
        .init(chatID: model.shownChat?.id, turnID: nil)
    }
    private var showsComposer: Bool { model.canChat && !(isSearching && model.openedChatID == nil) }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            // An iPad lists its chats in the sidebar or under the chat's title.
            let showsBeside =
                !isIPad && horizontalSizeClass == .regular && proxy.size.width >= Self.besideMinimumWidth
                && model.canChat
            HStack(spacing: 0) {
                if showsBeside {
                    OrbitMobileAskChatList(model: model)
                        .frame(width: min(320, proxy.size.width * 0.32))
                    Divider()
                }
                ZStack(alignment: .bottom) {
                    if horizontalSizeClass == .regular {
                        OrbitMobileAskPane(
                            model: model, listsElsewhere: isIPad || showsBeside,
                            switchesChats: isIPad && !(model.showsSidebar && model.showsAgentsAlone)
                        )
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            // Gone before the field's glass, which would show it behind the words.
                            VStack(spacing: 0) {
                                LinearGradient(
                                    colors: [OrbitMobileAskPane.ground.opacity(0), OrbitMobileAskPane.ground],
                                    startPoint: .top, endPoint: .bottom
                                )
                                .frame(height: 28)
                                OrbitMobileAskPane.ground
                            }
                            .padding(.top, -20)
                            .frame(height: composerHeight).allowsHitTesting(false)
                        }
                        // Around the room for the message field too, or the transcript ends in a cut above it.
                        .clipped()
                    } else {
                        let hasChats = !model.chats().isEmpty
                        if model.openedChatID == nil, !isSearching, !showsChatList || !hasChats {
                            NavigationStack {
                                OrbitMobileAskConversation(model: model, chatID: model.shownChat?.id)
                                    .orbitMobileAskPage(
                                        bottomInset: showsComposer ? composerHeight : 0, fromScreenEdge: showsComposer
                                    )
                                    .toolbar {
                                        if hasChats {
                                            ToolbarItem(placement: .topBarLeading) {
                                                Button("Chats", systemImage: "bubble.left.and.text.bubble.right") {
                                                    showsChatList = true
                                                }
                                            }
                                        }
                                    }
                            }
                        } else {
                            OrbitMobileAskStack(
                                model: model, isSearching: $isSearching, showsChatList: $showsChatList,
                                bottomInset: showsComposer ? composerHeight : 0, insetsFromScreenEdge: showsComposer)
                        }
                    }
                    if showsComposer {
                        composer.onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: { height in
                            // The transcript moves along with a prompt that grows.
                            withAnimation(
                                composerHeight > 0
                                    ? OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion) : nil
                            ) { composerHeight = height }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: showsComposer)
            }
        }
        // A tab restored at launch was opened by none of the actions that load them.
        .task(id: model.canAskLocally && !model.selectedSpaceIsLocked) { model.ensureLocalProvidersLoaded() }
        .onChange(of: model.openedChatID) { _, id in if id != nil { showsChatList = false } }
        .onChange(of: horizontalSizeClass) { _, size in if size == .regular { showsChatList = false } }
        .background {
            if model.shownChat?.runningTurn != nil {
                Button("Stop") { model.stopReply() }
                    .keyboardShortcut(".", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Actions - Subviews

    private var composer: some View {
        let returnTab = horizontalSizeClass != .regular ? model.returnWebTab : nil
        return VStack(spacing: 8) {
            OrbitMobileAskOfflineNotice(model: model)
            if let ask = model.askStore, let id = model.presentation.threadID {
                OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: id) { model.shownChat?.id == id }
            }
            if let returnTab {
                OrbitMobileWebTabReturnChip(
                    tab: returnTab,
                    favicons: model.browser.core.state.favicons
                ) {
                    model.returnToWebTab(returnTab.id)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(OhmMotion.inPlaceTransition)
            }
            OrbitMobileAskQuestion(model: model)
            OrbitMobileAskTabs(model: model)
            OrbitMobileAskDraftAttachments(model: model)
            if showsPad {
                OrbitAskScratchpadView(
                    key: composerScratchpadKey,
                    canSend: model.askIsReadyForScratchpad,
                    onClose: {
                        if let turnID = activeInlineScratchpadTurnID {
                            scratchpadStore.dismissTurn(turnID)
                        }
                        scratchpadStore.setComposerOpen(false, for: model.shownChat?.id)
                    }
                ) { url in
                    model.sendScratchpad(url, key: composerScratchpadKey)
                }
            } else if horizontalSizeClass == .regular {
                card
            } else {
                // An answer goes with none of them.
                if model.pendingQuestion == nil { OrbitMobilePromptOptions(model: model, edgeInset: 16) }
                HStack(alignment: .bottom, spacing: 8) {
                    OrbitMobilePromptField(model: model, followsPresentation: false)
                        .padding(.vertical, 13)
                        .contentShape(.rect)
                        .simultaneousGesture(TapGesture().onEnded { onComposerFocus?() })
                    if isIPad { padButton.padding(.bottom, 9) }
                    OrbitMobilePromptButton(model: model)
                        .padding(.bottom, 9)
                }
                .padding(.leading, 16)
                .padding(.trailing, 9)
                .modifier(OrbitMobileGrowingField(minHeight: OrbitMobileTokens.iphoneCapsuleHeight))
                .clipShape(.rect(cornerRadius: OrbitMobileTokens.iphoneCapsuleHeight / 2))
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: OrbitMobileTokens.iphoneCapsuleHeight / 2))
            }
        }
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: returnTab?.id)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: model.pendingQuestion?.id)
        .frame(maxWidth: OrbitMobileAskConversation.readingWidth)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, bottomOverlayInset + bottomClearance)
        .frame(maxWidth: .infinity)
    }

    /// An iPad's home indicator and window grabber lie under the card unless the keyboard does, and the drawing tools
    /// under the pad.
    private var bottomClearance: CGFloat {
        if showsPad { return OrbitAskScratchpadView.toolsHeight }
        guard horizontalSizeClass == .regular else { return 8 }
        return model.presentation.isKeyboardShown ? 12 : 28
    }

    /// The last finished turn requesting an inline scratch pad, if any.
    private var activeInlineScratchpadTurnID: UUID? {
        guard let turn = model.shownChat?.turns.last, !turn.state.isRunning,
            OrbitAskMarkdown.strippingScratchpad(from: turn.reply, isStreaming: false).showsScratchpad
        else { return nil }
        return turn.id
    }

    /// Whether the person writes by hand, where the field was.
    private var showsPad: Bool { isIPad && scratchpadStore.isComposerOpen(for: model.shownChat?.id) }

    private var padButton: some View {
        Button("Scratch Pad", systemImage: "pencil.and.scribble") {
            if let chatID = model.shownChat?.id, let turnID = activeInlineScratchpadTurnID {
                scratchpadStore.adoptDrawing(
                    from: .init(chatID: chatID, turnID: turnID),
                    to: composerScratchpadKey)
            }
            scratchpadStore.setComposerOpen(true, for: model.shownChat?.id)
        }
        .labelStyle(.iconOnly)
        .font(.body)
        .foregroundStyle(.secondary)
        .frame(width: 30, height: 30)
        .contentShape(.circle.inset(by: -7))
        .buttonStyle(.plain)
    }

    /// The words over what they go with, in one card, as on the Mac.
    private var card: some View {
        VStack(spacing: 8) {
            OrbitMobilePromptField(model: model, followsPresentation: false)
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .contentShape(.rect)
                .simultaneousGesture(TapGesture().onEnded { onComposerFocus?() })
                .modifier(OrbitMobileGrowingField())
                .clipped()
            HStack(spacing: 8) {
                OrbitMobilePromptOptions(model: model, isInCard: true)
                if isIPad { padButton }
                OrbitMobilePromptButton(model: model)
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
        }
        .clipShape(.rect(cornerRadius: 24))
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

/// Ask in a wide window, which has no navigation stack for it: the split view takes one in a tab for its own. With the
/// chats listed nowhere else, the chat slides over their list as a stack's page does.
struct OrbitMobileAskPane: View {
    // MARK: - Static Variables

    /// What the transcript fades into at both ends.
    static let ground = Color(uiColor: .systemBackground)

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the chats are listed beside this, in the sidebar or under the title, rather than in here.
    let listsElsewhere: Bool
    /// Whether the title opens the chats, where no list of them is on screen.
    let switchesChats: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsChatList = false

    // MARK: - Body

    var body: some View {
        let shownChat = model.shownChat
        let openedChatID = shownChat.flatMap { $0.turns.isEmpty && $0.remoteSessionID == nil ? nil : $0.id }
        let hasChats = !model.chats().isEmpty
        ZStack {
            if model.canChat, !listsElsewhere, openedChatID == nil, hasChats, showsChatList {
                OrbitMobileAskChatList(model: model).transition(.move(edge: .leading))
            } else {
                OrbitMobileAskConversation(model: model, chatID: shownChat?.id)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if model.canChat, hasChats || openedChatID != nil {
                            header(for: shownChat, openedChatID: openedChatID)
                                .background {
                                    LinearGradient(
                                        stops: [
                                            .init(color: Self.ground, location: 0.65),
                                            .init(color: Self.ground.opacity(0), location: 1),
                                        ], startPoint: .top, endPoint: .bottom
                                    )
                                    .padding(.bottom, -16).allowsHitTesting(false)
                                }
                        }
                    }
                    .scrollEdgeEffectHidden(true, for: [.top, .bottom])
                    .gesture(
                        DragGesture(minimumDistance: 20).onEnded {
                            if $0.startLocation.x < 30, $0.predictedEndTranslation.width > 120 {
                                if openedChatID != nil { model.startNewChat() }
                                if hasChats { showsChatList = true }
                            }
                        }, including: listsElsewhere ? .subviews : .all
                    )
                    .transition(.move(edge: .trailing))
            }
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .animation(
            OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion),
            value: listsElsewhere ? nil : openedChatID
        )
        .onChange(of: listsElsewhere) { _, isElsewhere in if isElsewhere { showsChatList = false } }
        .onChange(of: openedChatID) { _, id in if id != nil { showsChatList = false } }
    }

    // MARK: - Actions - Subviews

    /// The name of the chat, the way back to the list where it isn't beside, and what can be done with the chat.
    private func header(for shownChat: BrowserAskThread?, openedChatID: UUID?) -> some View {
        let returnTab = model.returnWebTab
        let title = shownChat?.title ?? String(localized: "Agents")
        return HStack(spacing: 12) {
            if !listsElsewhere {
                Button(
                    "Chats",
                    systemImage: openedChatID == nil ? "bubble.left.and.text.bubble.right" : "chevron.left"
                ) {
                    if openedChatID != nil { model.startNewChat() }
                    showsChatList = true
                }
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
            }
            Group {
                if switchesChats {
                    OrbitMobileAskChatSwitcher(model: model, title: title)
                } else {
                    Text(verbatim: title).font(.headline).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let returnTab {
                OrbitMobileWebTabReturnChip(
                    tab: returnTab,
                    favicons: model.browser.core.state.favicons,
                    minHeight: 38
                ) {
                    model.returnToWebTab(returnTab.id)
                }
                .transition(OhmMotion.inPlaceTransition)
            }
            if let chat = shownChat {
                Menu {
                    OrbitMobileAskChatMenu(model: model, chat: chat, isOpen: true, opensNext: listsElsewhere)
                        .labelStyle(.titleAndIcon)
                } label: {
                    Label("More", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: returnTab?.id)
    }
}

/// The chat's title, which opens this Space's chats.
private struct OrbitMobileAskChatSwitcher: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let title: String
    @State private var isPresented = false

    // MARK: - Body

    var body: some View {
        Button {
            isPresented = true
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: title).font(.headline).lineLimit(1)
                Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .contentShape(.capsule)
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(Text("Chats"))
        .accessibilityValue(Text(verbatim: title))
        .overlay(alignment: .trailing) {
            OrbitMobileAgentsDot(model: model, isForOtherChats: true).padding(.trailing, 6).allowsHitTesting(false)
        }
        .ohmPopover(isPresented: $isPresented, arrowEdge: .top) {
            OrbitMobileAskChatList(model: model) { isPresented = false }
                .padding(.top, 8)
                .frame(width: 340, height: 480)
        }
    }
}
