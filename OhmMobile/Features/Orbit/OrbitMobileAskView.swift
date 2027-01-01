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

    /// What the transcript fades into at both ends.
    static let ground = Color(uiColor: .systemBackground)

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
                        Text(verbatim: AgentTerminology.shared.title)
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
                                OrbitMobileAskChatMenu(model: model, chat: shownChat, isOpen: true)
                                    .labelStyle(.titleAndIcon)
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

/// Compact floating Liquid Glass pill above the composer showing live and completed subagents
/// for the current chat (`completed/total`), opening a native list sheet to inspect any subagent.
private struct OrbitMobileSubagentsPill: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let chatID: UUID
    let onOpen: (UUID) -> Void

    @Environment(\.ohmAccent) private var ohmAccent
    @State private var isPresented = false

    // MARK: - Body

    var body: some View {
        let items = ask.visibleSubagents(of: chatID)
        if !items.isEmpty {
            let active = items.count(where: \.isActive)
            let completed = items.count - active
            let needsApproval = items.count(where: \.needsApproval)
            Button {
                UIApplication.shared.dismissKeyboard()
                isPresented = true
            } label: {
                HStack(spacing: 6) {
                    if needsApproval > 0 {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(BrowserAskLifecycleState.needsInput.tone.color)
                    } else if active > 0 {
                        OrbitQuietProgressRing(size: 13)
                            .foregroundStyle(ohmAccent)
                    }
                    Image(systemName: "person.2")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(verbatim: "\(completed)/\(items.count)")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel(
                AgentTerminology.shared.clankerMode
                    ? (active > 0
                        ? Text("Mini-Clankers, \(completed) of \(items.count) complete, \(active) active")
                        : Text("Mini-Clankers, \(items.count) complete"))
                    : (active > 0
                        ? Text("Subagents, \(completed) of \(items.count) complete, \(active) active")
                        : Text("Subagents, \(items.count) complete"))
            )
            .sheet(isPresented: $isPresented) {
                OrbitMobileSubagentsSheet(ask: ask, chatID: chatID) { childID in
                    isPresented = false
                    onOpen(childID)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }
}

private struct OrbitMobileSubagentsSheet: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let chatID: UUID
    let onOpen: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ohmAccent) private var ohmAccent

    // MARK: - Body

    var body: some View {
        let items = ask.visibleSubagents(of: chatID)
        let active = items.filter(\.isActive)
        let finished = items.filter { !$0.isActive }
        NavigationStack {
            List {
                if !active.isEmpty {
                    Section("Active") {
                        ForEach(active) { row($0) }
                    }
                }
                if !finished.isEmpty {
                    Section(active.isEmpty ? AgentTerminology.shared.subagents : String(localized: "Completed")) {
                        ForEach(finished) { row($0) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(AgentTerminology.shared.subagents)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Actions - Rows

    private func row(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let canStop = item.isActive && ask.canStopSubagent(item.childThreadID)
        return HStack(spacing: 10) {
            Button {
                guard ask.visibleThread(item.childThreadID) != nil else { return }
                onOpen(item.childThreadID)
            } label: {
                HStack(spacing: 10) {
                    statusIcon(for: item)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.displayTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        subtitle(for: item)
                    }
                    Spacer(minLength: 8)
                    if let startedAt = item.startedAt, item.isActive {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(verbatim: AskSessionStore.elapsedClock(since: startedAt, relativeTo: context.date))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(verbatim: item.state.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if item.isActive {
                Button("Stop", systemImage: "stop.fill") {
                    guard ask.visibleThread(item.childThreadID) != nil else { return }
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                }
                .labelStyle(.iconOnly)
                .font(.caption.weight(.semibold))
                .foregroundStyle(canStop ? .secondary : .quaternary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .padding(-7)
                .buttonStyle(.plain)
                .disabled(!canStop)
            }
        }
    }

    @ViewBuilder
    private func statusIcon(for item: AskSessionStore.AskSubagentItem) -> some View {
        if item.needsApproval {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(BrowserAskLifecycleState.needsInput.tone.color)
        } else if item.isActive {
            OrbitQuietProgressRing(size: 16).foregroundStyle(ohmAccent)
        } else if item.state == .failed {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(BrowserAskLifecycleState.failed.tone.color)
        } else if item.providerID != nil {
            OrbitProviderIcon(providerID: item.providerID, size: 16)
        } else {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func subtitle(for item: AskSessionStore.AskSubagentItem) -> some View {
        let detail = [item.macName, item.summary.isEmpty ? nil : item.summary]
            .compactMap { $0 }
            .joined(separator: " · ")
        if !detail.isEmpty {
            Text(verbatim: detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// Downward pan over the composer dismisses the keyboard without triggering pills underneath.
private struct OrbitMobileKeyboardDismissPan: UIGestureRecognizerRepresentable {
    // MARK: - Variables

    let isEnabled: Bool

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = true
        recognizer.isEnabled = isEnabled
        recognizer.delegate = context.coordinator
        context.coordinator.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
        context.coordinator.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.state == .began {
            UIApplication.shared.dismissKeyboard()
        }
    }

    // MARK: - Types

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = false

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return false
            }
            var touched = view.hitTest(pan.location(in: view), with: nil)
            while let current = touched {
                if let textView = current as? UITextView, textView.isScrollEnabled,
                    textView.contentOffset.y > -textView.adjustedContentInset.top + 1
                {
                    return false
                }
                touched = current.superview
            }
            let velocity = pan.velocity(in: view)
            return velocity.y > 0 && abs(velocity.y) > abs(velocity.x) * 1.3
        }
    }
}
