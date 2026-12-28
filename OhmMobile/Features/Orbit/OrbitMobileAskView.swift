import SwiftUI
import UniformTypeIdentifiers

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
    @State private var composerHeight: CGFloat = 0
    @State private var isDropTargeted = false
    @State private var scratchpadStore = OrbitAskScratchpadStore.shared

    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var composerScratchpadKey: OrbitAskScratchpadStore.Key {
        .init(chatID: model.shownChat?.id, turnID: nil)
    }
    private var place: AskPlace? { model.presentation.conversation?.place }
    /// The way through the stack. The page a chat began on stays that chat's, so its first reply comes in right there.
    private var path: Binding<[AskPlace]> {
        Binding(
            get: {
                guard model.canChat else { return [] }
                return model.askPath.map { chatID(at: $0) == model.presentation.conversation?.begunID ? .new : $0 }
            },
            set: { next in
                let path = model.askPath
                if next.count < path.count { model.goTo(next.isEmpty ? .list : path[next.count - 1]) }
            })
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let isRegular = horizontalSizeClass == .regular
            let listsBeside =
                !isIPad && isRegular && proxy.size.width >= Self.besideMinimumWidth && model.canChat
            // An iPad lists its chats in the sidebar or under the chat's title.
            let listsElsewhere = isRegular && (isIPad || listsBeside)
            let showsComposer = model.canChat && (place != .list || listsElsewhere)
            HStack(spacing: 0) {
                if listsBeside {
                    OrbitMobileAskChatList(model: model)
                        .frame(width: min(320, proxy.size.width * 0.32))
                    Divider()
                }
                ZStack(alignment: .bottom) {
                    if isRegular {
                        OrbitMobileAskPane(
                            model: model, listsElsewhere: listsElsewhere,
                            switchesChats: isIPad && !(model.showsSidebar && model.showsAgents)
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
                            .frame(height: showsComposer ? composerHeight : 0).allowsHitTesting(false)
                        }
                        // Around the room for the message field too, or the transcript ends in a cut above it.
                        .clipped()
                    } else {
                        stack.ignoresSafeArea(.container, edges: .horizontal)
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
        // The keyboard goes down as the message field leaves, not once it is gone.
        .onChange(of: place == .list) { _, isAtList in
            guard isAtList else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .background {
            if model.shownChat?.runningTurn != nil {
                Button("Stop") { model.stopReply() }
                    .keyboardShortcut(".", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Actions - Stack

    private var stack: some View {
        NavigationStack(path: path) {
            page(bottomInset: bottomOverlayInset) {
                if model.canChat {
                    OrbitMobileAskChatList(model: model, isPage: true)
                } else {
                    OrbitMobileAskConversation(model: model, chatID: nil)
                        .toolbar { OrbitMobileAskCloseItem(model: model) }
                }
            }
            .navigationDestination(for: AskPlace.self) { place in
                let chat = chatID(at: place).flatMap { model.askStore?.thread($0) }
                page(bottomInset: composerHeight) {
                    OrbitMobileAskConversation(model: model, chatID: chat?.id)
                        .navigationTitle(chat?.title ?? String(localized: "New Chat"))
                        .toolbar {
                            if let chat {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Menu("More", systemImage: "ellipsis") {
                                        OrbitMobileAskChatMenu(model: model, chat: chat, isOpen: true)
                                            .labelStyle(.titleAndIcon)
                                    }
                                    .tint(.primary)
                                }
                            }
                            OrbitMobileAskCloseItem(model: model)
                        }
                }
            }
        }
    }

    private func chatID(at place: AskPlace) -> UUID? {
        if case .chat(let id) = place { id } else { model.presentation.conversation?.begunID }
    }

    /// A page of the stack: it ends above what floats over its bottom, and what scrolls beneath that fades out. A stack
    /// hands its pages no room set aside outside it, so each page sets it aside.
    private func page(bottomInset: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        let ground = OrbitMobileAskPane.ground
        return content()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                LinearGradient(colors: [ground.opacity(0), ground], startPoint: .top, endPoint: .center)
                    .ignoresSafeArea(.container).frame(height: bottomInset).allowsHitTesting(false)
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .containerBackground(ground, for: .navigation).navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Actions - Composer

    private var composer: some View {
        VStack(spacing: 8) {
            OrbitMobileAskOfflineNotice(model: model)
            if let ask = model.askStore, let id = model.presentation.threadID {
                OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: id) { model.shownChat?.id == id }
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
                let capsule = RoundedRectangle(cornerRadius: OrbitMobileTokens.iphoneCapsuleHeight / 2)
                HStack(alignment: .bottom, spacing: 8) {
                    OrbitMobileAskAddButton(model: model)
                        .padding(.bottom, 9)
                    OrbitMobilePromptField(model: model, onFocusTap: onComposerFocus)
                        .padding(.vertical, 13)
                    if isIPad { padButton.padding(.bottom, 9) }
                    OrbitMobilePromptButton(model: model)
                        .padding(.bottom, 9)
                }
                .padding(.leading, 9)
                .padding(.trailing, 9)
                .modifier(OrbitMobileGrowingField(minHeight: OrbitMobileTokens.iphoneCapsuleHeight))
                .clipShape(capsule)
                .glassEffect(.regular.interactive(), in: capsule)
                .overlay {
                    if isDropTargeted {
                        capsule.strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                    }
                }
                .onDrop(of: [.image, .fileURL, .data], isTargeted: $isDropTargeted, perform: handleDrop)
            }
        }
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
        let shape = RoundedRectangle(cornerRadius: 24)
        return VStack(spacing: 8) {
            OrbitMobilePromptField(model: model, onFocusTap: onComposerFocus)
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .modifier(OrbitMobileGrowingField())
                .clipped()
            HStack(spacing: 8) {
                OrbitMobileAskAddButton(model: model)
                OrbitMobilePromptOptions(model: model, isInCard: true)
                if isIPad { padButton }
                OrbitMobilePromptButton(model: model)
            }
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
        }
        .clipShape(shape)
        .glassEffect(.regular, in: shape)
        .overlay {
            if isDropTargeted {
                shape.strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.image, .fileURL, .data], isTargeted: $isDropTargeted, perform: handleDrop)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard OrbitMobileAskAttachmentImporter.shouldImportAsAttachments(providers, forPaste: false) else {
            return false
        }
        OrbitMobileAskAttachmentImporter.state(for: model).importProviders(providers, in: model)
        return true
    }
}

/// The way out of Ask, at the end of the bar on every page of its stack.
struct OrbitMobileAskCloseItem: ToolbarContent {
    let model: MobileBrowserRootModel

    var body: some ToolbarContent {
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button("Close", systemImage: "xmark", action: model.leaveAsk).tint(.primary)
        }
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

    // MARK: - Body

    var body: some View {
        let showsList = model.canChat && !listsElsewhere && model.presentation.conversation?.place == .list
        ZStack {
            if showsList {
                OrbitMobileAskChatList(model: model).transition(.move(edge: .leading))
            } else {
                OrbitMobileAskConversation(model: model, chatID: model.shownChat?.id)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        header(for: model.shownChat).background {
                            LinearGradient(
                                stops: [
                                    .init(color: Self.ground, location: 0.65),
                                    .init(color: Self.ground.opacity(0), location: 1),
                                ], startPoint: .top, endPoint: .bottom
                            )
                            .padding(.bottom, -16).allowsHitTesting(false)
                        }
                    }
                    .scrollEdgeEffectHidden(true, for: [.top, .bottom])
                    .gesture(
                        DragGesture(minimumDistance: 20).onEnded {
                            if $0.startLocation.x < 30, $0.predictedEndTranslation.width > 120 { model.goTo(.list) }
                        }, including: listsElsewhere ? .subviews : .all
                    )
                    .transition(.move(edge: .trailing))
            }
        }
        .background(Self.ground)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .animation(OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion), value: showsList)
    }

    // MARK: - Actions - Subviews

    /// The way back to the list where it isn't elsewhere, the name of the chat, what can be done with it, and the way
    /// out.
    private func header(for shownChat: BrowserAskThread?) -> some View {
        let title = shownChat?.title ?? String(localized: "Agents")
        return HStack(spacing: 12) {
            if model.canChat, !listsElsewhere { button("Chats", systemImage: "chevron.left") { model.goTo(.list) } }
            Group {
                if switchesChats, model.canChat {
                    OrbitMobileAskChatSwitcher(model: model, title: title)
                } else {
                    Text(verbatim: title).font(.headline).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let chat = shownChat {
                Menu {
                    OrbitMobileAskChatMenu(model: model, chat: chat, isOpen: true).labelStyle(.titleAndIcon)
                } label: {
                    Label("More", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            button("Close", systemImage: "xmark", action: model.leaveAsk)
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func button(
        _ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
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
