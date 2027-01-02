import SwiftUI

/// One run over the whole height: what it did and does, with all of it open to inspection, and the message field.
struct VersoChatView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let run: UUID
    var showsPageButton = true
    var isFront = true
    @State private var didAppear = false

    private var chat: BrowserAskThread? { model.askStore?.visibleThreadMetadata(run) }
    /// The screen asked for here, by a tap on its picture, an approval or Take Over.
    private var takeoverID: UUID? { model.askStore?.activeTakeover.flatMap { $0.chatID == run ? $0.id : nil } }

    // MARK: - Body

    var body: some View {
        OrbitMobileAskConversation(model: model, chatID: run)
            .id(run)
            .safeAreaInset(edge: .top, spacing: 0) { topBar }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Never for a moment the field of another run.
                if isFront, model.canChat, model.shownChatID == run { VersoComposer(model: model, run: run) }
            }
            .scrollEdgeEffectHidden(true, for: [.top, .bottom])
            .clipped()
            .geometryGroup()
            .transaction { if !didAppear { $0.disablesAnimations = true } }
            .onAppear { DispatchQueue.main.async { didAppear = true } }
            .modifier(OrbitMobilePicturePresenter())
            .accessibilityAction(.escape, leave)
            .task(id: [isFront ? run : nil, model.shownSpaceID, model.presentation.threadID]) {
                guard isFront else { return }
                if model.presentation.threadID != run { model.compose(to: run) }
            }
            .onChange(of: model.movedChatID) { _, moved in if isFront, let moved { model.go(.chat(moved)) } }
            .onChange(of: takeoverID) { _, id in if isFront, id != nil { model.go(.drive(run)) } }
    }

    // MARK: - Actions

    /// An open book shows a page's run without the stage being at it, which then goes back from it all the same.
    private func leave() {
        if model.stage != .chat(run) { model.go(.chat(run), animated: false) }
        model.go(.back)
    }

    // MARK: - Actions - Subviews

    private var topBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button("Back", systemImage: "chevron.backward", action: leave)
                    .labelStyle(.iconOnly).font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                    .contentShape(.circle).glassEffect(.regular.interactive(), in: .circle)
                title.frame(maxWidth: .infinity)
                if showsPageButton { VersoPageButton(model: model) } else { Color.clear.frame(width: 44, height: 44) }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.bottom, 2)
        .background {
            LinearGradient(
                stops: [
                    .init(color: OrbitMobileAskConversation.ground, location: 0.7),
                    .init(color: OrbitMobileAskConversation.ground.opacity(0), location: 1),
                ], startPoint: .top, endPoint: .bottom
            )
            .padding(.bottom, -20).ignoresSafeArea(.container, edges: .top).allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var title: some View {
        if let ask = model.askStore, let chat {
            let name = OrbitAgentInsight.title(chat.title)
            Menu {
                VersoRunMenu(model: model, chat: chat, isOpen: true) { model.perform($0, on: $1) }
            } label: {
                VStack(spacing: 0) {
                    Text(verbatim: name.isEmpty ? String(localized: "New Chat") : name).font(.subheadline.bold())
                    Text(verbatim: ask.place(of: chat) ?? String(localized: "On-Device"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1).frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityHint(Text("Chat actions"))
        }
    }
}

/// Turns back to the page under Agents, or to the tabs where there is none.
struct VersoPageButton: View {
    let model: MobileBrowserRootModel

    var body: some View {
        let hasPage = model.shownWebTabID != nil
        Button(hasPage ? "Page" : "Tabs", systemImage: hasPage ? "arrow.uturn.backward" : "square.on.square") {
            model.go(.page)
        }
        .labelStyle(.titleAndIcon).font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(height: 44)
        .contentShape(.capsule).glassEffect(.regular.interactive(), in: .capsule).buttonStyle(.plain)
    }
}

/// What can be done to a chat, in its row's menu and under its title.
struct VersoRunMenu: View {
    let model: MobileBrowserRootModel
    let chat: BrowserAskThread
    var isOpen = false
    let perform: (AskChatAction, BrowserAskThread) -> Void

    var body: some View {
        if let ask = model.askStore, ask.isVisible(chat) {
            let status = ask.effectiveLifecycleState(of: chat)
            Group {
                if isOpen { Button("Find in Chat", systemImage: "magnifyingglass") { model.askFinder.isShown = true } }
                ForEach(AskChatAction.allCases.filter { $0 != .delete }) { action in
                    AskChatActionButton(
                        action: action, chat: chat, perform: perform, settleBlocker: status.settleBlocker)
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

/// A run's menu and swipes in a list, and what they ask first.
struct VersoRunActions: ViewModifier {
    // MARK: - Types

    private enum Dialog { case rename, delete }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let run: BrowserAskThread
    let ask: AskSessionStore
    /// Takes the place of the swipes the person chose, for a run at work.
    var stop: (() -> Void)?
    var setAside: (() -> Void)?
    @State private var dialog: Dialog?
    @State private var newTitle = ""

    // MARK: - Body

    func body(content: Content) -> some View {
        swipes(content)
            .contextMenu {
                Group {
                    if let setAside { Button("Not Now", systemImage: "clock", action: setAside) }
                    VersoRunMenu(model: model, chat: run, perform: perform)
                    Divider()
                    Button("Rename", systemImage: "pencil") { (newTitle, dialog) = (run.title, .rename) }
                    AskChatActionButton(action: .delete, chat: run, perform: perform)
                }
                .labelStyle(.titleAndIcon)
            }
            .confirmationDialog("Delete Chat?", isPresented: shows(.delete), titleVisibility: .visible) {
                Button("Delete", role: .destructive) { model.perform(.delete, on: run) }
            } message: {
                Text("“\(OrbitAgentInsight.title(run.title))” will be permanently deleted.")
            }
            .alert("Rename Chat", isPresented: shows(.rename)) {
                TextField("Chat title", text: $newTitle)
                Button("Save") { ask.renameThread(run.id, to: newTitle) }
                Button("Cancel", role: .cancel) {}
            }
    }

    @ViewBuilder
    private func swipes(_ content: Content) -> some View {
        if let stop {
            content.swipeActions(allowsFullSwipe: false) {
                Button("Stop", systemImage: "stop.fill", action: stop).tint(OhmStatusTone.danger.color)
            }
        } else {
            content.askChatSwipes(for: run, status: ask.effectiveLifecycleState(of: run), perform: perform)
        }
    }

    // MARK: - Actions

    private func perform(_ action: AskChatAction, on run: BrowserAskThread) {
        if action == .delete { dialog = .delete } else { model.perform(action, on: run) }
    }

    private func shows(_ shown: Dialog) -> Binding<Bool> {
        Binding(get: { dialog == shown }, set: { if !$0, dialog == shown { dialog = nil } })
    }
}
