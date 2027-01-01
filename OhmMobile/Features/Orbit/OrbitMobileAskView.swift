import SwiftUI
import UniformTypeIdentifiers

/// Ask in a tab of its own, wrapping the unified `OrbitMobileAskPane` in `.full` placement.
struct OrbitMobileAskView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var bottomOverlayInset: CGFloat = 0
    var onComposerFocus: (() -> Void)?

    // MARK: - Body

    var body: some View {
        OrbitMobileAskPane(
            model: model,
            placement: .full,
            bottomOverlayInset: bottomOverlayInset,
            onComposerFocus: onComposerFocus
        )
    }
}

/// Unified Ask pane shared by full-screen Agents (`.full`) and iPad's side panel (`.beside`).
struct OrbitMobileAskPane: View {
    // MARK: - Types

    enum Placement: Equatable, Sendable {
        case full
        case beside
    }

    // MARK: - Static Variables

    static let ground = OrbitMobileAskConversation.ground

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let placement: Placement
    var bottomOverlayInset: CGFloat = 0
    var onComposerFocus: (() -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDropTargeted = false
    @State private var scratchpadStore = OrbitAskScratchpadStore.shared

    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var isRegular: Bool { horizontalSizeClass == .regular }
    private var usesPopoverSwitcher: Bool { placement == .beside || isRegular }
    private var horizontalInset: CGFloat { placement == .beside ? 12 : 16 }
    private var composerScratchpadKey: OrbitAskScratchpadStore.Key {
        .init(chatID: model.shownChatID, turnID: nil)
    }
    /// The last finished turn requesting an inline scratch pad, if any.
    private func activeInlineScratchpadTurnID() -> UUID? {
        guard let chatID = model.shownChatID,
            let turn = model.askStore?.threadContentSnapshot(chatID)?.turns.last, !turn.state.isRunning,
            OrbitAskMarkdown.strippingScratchpad(from: turn.reply, isStreaming: false).showsScratchpad
        else { return nil }
        return turn.id
    }
    /// Whether the person writes by hand, where the field was.
    private var showsPad: Bool { isIPad && scratchpadStore.isComposerOpen(for: model.shownChatID) }
    /// An iPad's home indicator and window grabber lie under the card unless the keyboard does, and the drawing tools
    /// under the pad.
    private var bottomClearance: CGFloat {
        if showsPad { return OrbitAskScratchpadView.toolsHeight }
        guard isRegular else { return 8 }
        return model.presentation.isKeyboardShown ? 12 : 28
    }

    // MARK: - Body

    var body: some View {
        OrbitMobileAskConversation(model: model, chatID: model.shownChatID)
            .safeAreaInset(edge: .top, spacing: 0) {
                topChrome
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.canChat {
                    composerWithFade()
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .scrollEdgeEffectHidden(true, for: [.top, .bottom])
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            // Around the room for the message field too, or the transcript ends in a cut above it.
            .clipped()
            .background(Self.ground.ignoresSafeArea(.container, edges: .top))
            .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: model.canChat)
            // A tab restored at launch was opened by none of the actions that load them.
            .task(id: model.canAskLocally && !model.selectedSpaceIsLocked) { model.ensureLocalProvidersLoaded() }
            .background {
                if model.shownChatSummary?.isRunning == true {
                    Button("Stop") { model.stopReply() }
                        .keyboardShortcut(".", modifiers: .command)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
            .modifier(OrbitMobilePicturePresenter())
    }

    // MARK: - Actions - Header & Strip

    private var topChrome: some View {
        VStack(spacing: 4) {
            header(for: model.shownChatSummary)
            OrbitMobileAgentStrip(model: model, edgeInset: horizontalInset)
        }
        .background {
            VStack(spacing: 0) {
                Self.ground
                Self.ground.frame(height: 12)
                LinearGradient(
                    colors: [Self.ground, Self.ground.opacity(0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 24)
            }
            .padding(.bottom, -36)
            .ignoresSafeArea(.container, edges: .top)
            .allowsHitTesting(false)
        }
    }

    private func header(for shownChatSummary: AskShellThreadSummary?) -> some View {
        let title = shownChatSummary?.title ?? String(localized: "New Chat")
        let shownChat = shownChatSummary.flatMap { model.askStore?.threadContentSnapshot($0.id) }
        let showsHeaderNewChat = model.canChat && !(placement == .full && model.showsSidebar)
        let showsActionGroup = showsHeaderNewChat || shownChat != nil || placement == .beside
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Group {
                    if model.canChat {
                        OrbitMobileAskChatSwitcher(
                            model: model, title: title, usesPopover: usesPopoverSwitcher,
                            keepsBeside: placement == .beside)
                    } else {
                        Text(verbatim: String(localized: "Agents"))
                            .font(.headline)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if showsActionGroup {
                    HStack(spacing: 0) {
                        if showsHeaderNewChat {
                            groupHeaderButton("New Chat", systemImage: "square.and.pencil") {
                                model.startNewChat()
                            }
                        }
                        if let shownChat {
                            Menu {
                                VersoRunMenu(model: model, chat: shownChat, isOpen: true) {
                                    model.perform($0, on: $1)
                                }
                            } label: {
                                Label("More", systemImage: "ellipsis")
                                    .labelStyle(.iconOnly)
                                    .frame(width: 44, height: 44)
                                    .contentShape(.rect)
                            }
                        }
                        if placement == .beside {
                            groupHeaderButton("Open Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                                model.showAsk(focus: false)
                            }
                        }
                    }
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
                if placement == .beside {
                    Button("Close", systemImage: "xmark", action: closePane)
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                        .glassEffect(.regular.interactive(), in: .circle)
                } else if isRegular {
                    Button("Show Beside Page", systemImage: "sidebar.right") {
                        model.restoresAgentsBesideOnLeave = true
                        model.leaveAsk()
                    }
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
                }
            }
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .padding(.horizontal, horizontalInset)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func groupHeaderButton(
        _ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }

    private func closePane() {
        switch placement {
        case .full: model.leaveAsk()
        case .beside: model.send(.setAgentsBeside(false))
        }
    }

    // MARK: - Actions - Composer

    private func composerWithFade() -> some View {
        let ground = Self.ground
        return
            composer
            .gesture(OrbitMobileKeyboardDismissPan(isEnabled: model.presentation.isKeyboardShown))
            .background {
                // Gone before the field's glass, which would show it behind the words.
                VStack(spacing: 0) {
                    LinearGradient(colors: [ground.opacity(0), ground], startPoint: .top, endPoint: .bottom)
                        .frame(height: 28)
                    ground
                }
                .padding(.top, -20)
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(false)
            }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if let ask = model.askStore, let chatID = model.shownChatID {
                OrbitMobileSubagentsPill(
                    ask: ask,
                    chatID: chatID,
                    onOpen: { childID in
                        if placement == .beside, let child = ask.visibleThread(childID),
                            ask.spaceID(of: child) == model.browser.shownSpace?.id
                        {
                            model.goTo(.chat(childID))
                        } else {
                            model.showAsk(.chat(childID))
                        }
                    }
                )
            }
            OrbitMobileAskProblems(model: model)
            if let ask = model.askStore, let id = model.presentation.threadID {
                OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: id) { model.shownChatID == id }
            }
            OrbitMobileAskQuestion(model: model)
            OrbitMobileAskTabs(model: model)
            OrbitMobileAskDraftAttachments(model: model)
            if showsPad {
                OrbitAskScratchpadView(
                    key: composerScratchpadKey,
                    origin: model.scratchpadOrigin,
                    onClose: {
                        if let turnID = activeInlineScratchpadTurnID() {
                            scratchpadStore.dismissTurn(turnID)
                        }
                        scratchpadStore.setComposerOpen(false, for: model.shownChatID)
                    }
                ) { url, origin in
                    model.sendScratchpad(url, key: .init(chatID: origin.chatID, turnID: nil), from: origin)
                }
            } else if isRegular {
                card
            } else {
                // An answer goes with none of them.
                if model.pendingQuestion == nil {
                    OrbitMobilePromptOptions(model: model, edgeInset: horizontalInset)
                }
                let capsule = RoundedRectangle(cornerRadius: OrbitMobileTokens.iphoneCapsuleHeight / 2)
                attachDropTarget(shape: capsule) {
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
                }
            }
        }
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: model.pendingQuestion?.id)
        .frame(maxWidth: OrbitMobileAskConversation.readingWidth)
        .padding(.horizontal, horizontalInset)
        .padding(.top, 8)
        .padding(.bottom, bottomOverlayInset + bottomClearance)
        .frame(maxWidth: .infinity)
    }

    private var padButton: some View {
        Button("Scratch Pad", systemImage: "pencil.and.scribble") {
            if let chatID = model.shownChatID, let turnID = activeInlineScratchpadTurnID() {
                scratchpadStore.adoptDrawing(
                    from: .init(chatID: chatID, turnID: turnID),
                    to: composerScratchpadKey)
            }
            scratchpadStore.setComposerOpen(true, for: model.shownChatID)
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
        return attachDropTarget(shape: shape) {
            VStack(spacing: 8) {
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
        }
    }

    private func attachDropTarget<Content: View>(
        shape: some InsettableShape, @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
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

/// The chat's title trigger, opening either the Agents switcher on compact or the chat-list popover on wide/side panels.
private struct OrbitMobileAskChatSwitcher: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let title: String
    let usesPopover: Bool
    var keepsBeside = false
    @State private var isPresented = false

    // MARK: - Body

    var body: some View {
        Button {
            if usesPopover {
                isPresented = true
            } else {
                model.overview.open(side: .agents)
            }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: title).font(.headline).lineLimit(1).truncationMode(.tail)
                OrbitMobileAgentsDot(model: model, isForOtherChats: true)
                    .allowsHitTesting(false)
                Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .contentShape(.capsule)
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(Text("Chats"))
        .accessibilityValue(Text(verbatim: title))
        .ohmPopover(isPresented: $isPresented, arrowEdge: .top) {
            OrbitMobileAskChatList(model: model, keepsBeside: keepsBeside) { isPresented = false }
                .padding(.top, 8)
                .frame(width: 340, height: 480)
        }
    }
}
