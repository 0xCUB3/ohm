import AppKit
import OhmMemory
import SwiftUI

private typealias AskSource = BrowserAskPageContext.Source

extension BrowserRootModel {
    func askPage(_ id: UUID) -> BrowserPage? {
        guard !browser.isPrivateBrowsing, !selectedSpaceIsLocked, let space = browser.shownSpace,
            space.tabs.models.contains(where: { $0.id == id && !$0.isStartPage })
        else { return nil }
        return pages.residentPage(matching: .init(tabID: id, spaceID: space.id, profileID: space.profileID))
    }

    func askSource(_ id: UUID) -> BrowserAskPageContext.Source? {
        guard let page = askPage(id), let url = page.linkToCopy?.url,
            url.user == nil, url.password == nil, ["http", "https"].contains(url.scheme?.lowercased())
        else { return nil }
        let title = page.live.title.isEmpty ? url.host() ?? url.absoluteString : String(page.live.title.prefix(160))
        return .init(id: id, address: url.absoluteString, title: title)
    }

    /// Only resident pages in this window's unlocked Space, never a fallback tab.
    func readSources(_ picks: [BrowserAskPageContext.Source]) async -> [BrowserAskPageContext.Source]? {
        guard (1...6).contains(picks.count), let space = browser.shownSpace?.id else { return nil }
        var result: [BrowserAskPageContext.Source] = []
        for var source in picks {
            guard !Task.isCancelled, space == browser.shownSpace?.id,
                askSource(source.id)?.address == source.address, let page = askPage(source.id),
                let raw = await page.enginePage.evaluate(
                    """
                    const root = document.querySelector('main,article') || document.body;
                    const nodes = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
                    let text = '', node;
                    while (text.length < 4500 && (node = nodes.nextNode())) {
                      const el = node.parentElement, value = node.data.trim();
                      if (value && el && !el.isContentEditable && !el.closest('textarea,select,script,style,[hidden],[aria-hidden=true]') &&
                          el.checkVisibility({visibilityProperty:true, opacityProperty:true})) text += value + '\\n';
                    }
                    return text.trim().slice(0,4500);
                    """,
                    in: .agent, timeout: .milliseconds(900))?.json,
                let text = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)), !text.isEmpty,
                page === askPage(source.id)
            else { return nil }
            source.excerpt = text
            result.append(source)
        }
        guard !Task.isCancelled, space == browser.shownSpace?.id,
            picks.allSatisfy({ askSource($0.id)?.address == $0.address })
        else { return nil }
        return result
    }
}

extension BrowserAskPageContext {
    @MainActor
    init?(page: BrowserPage?) {
        guard let page, let link = page.linkToCopy, link.url != nil else {
            return nil
        }
        self.init(link: link, title: page.live.title)
    }
}

/// Ultra-minimal Typst/Orbit Ask view for when an Ask thread is opened as a normal Tab
/// or normal Orbit Split Pane. 100% self-contained with zero legacy Ohm chrome dependencies.
struct OrbitAskTabView: View {
    /// Optional independent thread binding (used by the Companion Ask Drawer so it never collides
    /// with the full Ask tab's `ask.selectedThreadID`).
    var boundThreadID: Binding<UUID?>? = nil
    var isDrawerPresented: Bool = false
    var onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    var onExpandToFullTab: (() -> Void)? = nil
    var onCloseDrawer: (() -> Void)? = nil
    var onClearDone: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let ask = ohm?.intelligence?.ask {
                OrbitAskTabContent(
                    ask: ask,
                    boundThreadID: boundThreadID,
                    isDrawerPresented: isDrawerPresented,
                    onOpenSettings: onOpenSettings,
                    onExpandToFullTab: onExpandToFullTab,
                    onCloseDrawer: onCloseDrawer,
                    onClearDone: onClearDone
                )
            } else {
                VStack(spacing: 6) {
                    Text("Ask unavailable")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                    Text("Ask isn’t available in a private window.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(colorScheme == .dark ? Color(white: 0.09) : Color.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard let ask = ohm?.activate().ask, ask.providers.isEmpty else { return }
            await ask.refreshProviders()
        }
        .accessibilityIdentifier("orbit-ask-tab")
    }
}

// MARK: - Tab Content

private struct OrbitAskTabContent: View {
    static let readingWidth: CGFloat = 680

    let ask: AskSessionStore
    let boundThreadID: Binding<UUID?>?
    let isDrawerPresented: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onExpandToFullTab: (() -> Void)?
    let onCloseDrawer: (() -> Void)?
    let onClearDone: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isComposerFocused: Bool
    @State private var showsStop = false
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @State private var chosen: [AskSource] = []
    @State private var reading = false
    @State private var sourceError = false
    @State private var changedSources: [String] = []

    private func comparisonActions(_ sources: [AskSource], turn: BrowserAskTurn) -> some View {
        HStack {
            if !changedSources.isEmpty {
                Text("Changed: \(changedSources.joined(separator: ", "))").lineLimit(1).help(
                    changedSources.joined(separator: "\n"))
            }
            Spacer()
            Button("Edit tabs") {
                chosen = sources
                sourceError = false
                if trimmedPrompt.isEmpty { ask.setDraft(turn.prompt, for: thread?.id) }
            }
            Button("Refresh", systemImage: "arrow.clockwise") {
                chosen = sources
                ask.setDraft(turn.prompt, for: thread?.id)
                submitOrStop()
            }.disabled(!trimmedPrompt.isEmpty || ask.sendBlocker(in: thread) != nil)
        }
        .font(.caption).disabled(reading)
        .task(id: [turn.id, model?.browser.shownTab?.id, isDrawerPresented ? thread?.id : nil]) {
            changedSources = []
            guard isDrawerPresented || onCloseDrawer == nil else { return }
            for source in sources {
                let current = await model?.readSources([source])?.first
                if Task.isCancelled { return }
                if current?.excerpt != source.excerpt { changedSources.append(source.title) }
            }
        }
    }

    private var sourceMenu: some View {
        Menu {
            ForEach(model?.browser.shownSpace?.tabs.models.compactMap { model?.askSource($0.id) } ?? []) { source in
                let picked = chosen.contains { $0.id == source.id }
                Button {
                    sourceError = false
                    if picked { chosen.removeAll { $0.id == source.id } } else { chosen.append(source) }
                } label: {
                    Label(source.title, systemImage: picked ? "checkmark" : "rectangle.on.rectangle")
                }
                .disabled(!picked && chosen.count >= 6)
            }
            if !chosen.isEmpty {
                Button("Clear tabs", systemImage: "xmark") {
                    chosen = []
                    sourceError = false
                }
            }
        } label: {
            let title = chosen.count == 1 ? "1 tab" : "\(chosen.count) tabs"
            Label(chosen.isEmpty ? "Tabs" : title, systemImage: "rectangle.on.rectangle")
                .font(.caption)
        }
        .menuStyle(.borderlessButton).fixedSize().disabled(reading)
        .help("Choose up to six open pages to compare")
    }

    private var activeThreadID: UUID? {
        if let boundThreadID {
            return boundThreadID.wrappedValue
        }
        return ask.selectedThreadID
    }

    private func selectThread(_ id: UUID?) {
        if let boundThreadID {
            boundThreadID.wrappedValue = id
        } else {
            ask.selectedThreadID = id
        }
    }

    private func ensureActiveThread() -> BrowserAskThread {
        if let thread { return thread }
        let created = ask.startThread(select: boundThreadID == nil)
        if let boundThreadID {
            boundThreadID.wrappedValue = created.id
        }
        return created
    }

    private var thread: BrowserAskThread? {
        if let id = activeThreadID {
            return ask.thread(id)
        }
        return boundThreadID == nil ? ask.selectedThread : nil
    }
    private var host: BrowserAskHost? { ask.host(of: thread) }
    private var hasOnlineLinkedMac: Bool {
        ask.hosts.contains { !$0.isLocal && $0.isReachable }
    }

    private var draftText: String {
        ask.draft(for: thread?.id)
    }

    private var trimmedPrompt: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { ask.draft(for: thread?.id) },
            set: { ask.setDraft($0, for: thread?.id) }
        )
    }

    private var canSend: Bool {
        (!trimmedPrompt.isEmpty || !chosen.isEmpty) && !reading && ask.sendBlocker(in: thread) == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            hairline
            transcriptArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    composerBar
                }
        }
        .onChange(of: thread?.hostDeviceID) {
            chosen = []
            sourceError = false
        }
        .task(id: thread?.id) {
            chosen = []
            sourceError = false
            if let id = thread?.id {
                await ask.refreshMemoryReceipts(in: id)
            }
            if onCloseDrawer != nil && isDrawerPresented {
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled && isDrawerPresented { isComposerFocused = true }
            }
        }
        .onChange(of: isDrawerPresented, initial: true) { _, presented in
            guard onCloseDrawer != nil else { return }
            if presented {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if isDrawerPresented { isComposerFocused = true }
                }
            } else {
                isComposerFocused = false
            }
        }
        .task(id: thread?.runningTurn?.id) {
            showsStop = false
            guard thread?.isRunning == true else { return }
            try? await Task.sleep(for: .milliseconds(350))
            showsStop = !Task.isCancelled
        }
    }

    // MARK: - Header (32 pt)

    private var header: some View {
        HStack(spacing: 8) {
            threadSwitcherMenu
            if thread?.isRunning == true {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
            }
            Spacer(minLength: 8)
            if let thread, thread.boundTabID != nil && (thread.isRunning || thread.leaseHeldByUser) {
                Button {
                    if thread.leaseHeldByUser {
                        ask.handBack(thread.id)
                    } else {
                        ask.takeOver(thread.id)
                    }
                } label: {
                    Text(thread.leaseHeldByUser ? "Resume" : "Take Over")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            if hasOnlineLinkedMac {
                OrbitAskHostMenu(
                    ask: ask,
                    selectedHostID: thread?.hostDeviceID,
                    isDisabled: thread?.isRunning == true
                ) { hostID in
                    let active = ensureActiveThread()
                    ask.setHost(hostID, for: active.id)
                }
            }
            HStack(spacing: 4) {
                // Full tab keeps `+` in header; compact Ask drawer keeps New Thread inside the title menu for restraint.
                if onCloseDrawer == nil {
                    Button {
                        let created = ask.startThread(select: boundThreadID == nil)
                        selectThread(created.id)
                        isComposerFocused = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New Thread")
                    .accessibilityLabel("New Thread")
                    .accessibilityIdentifier("orbit-ask-new-thread")
                }

                if let onExpandToFullTab {
                    Button(action: onExpandToFullTab) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open as Full Tab")
                    .accessibilityLabel("Open as Full Tab")
                    .accessibilityIdentifier("orbit-ask-drawer-expand")
                }

                if let onCloseDrawer {
                    Button(action: onCloseDrawer) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Close Ask (⇧⌘A)")
                    .accessibilityLabel("Close Ask")
                    .accessibilityIdentifier("orbit-ask-drawer-close")
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }

    private var threadSwitcherMenu: some View {
        Menu {
            Button {
                let created = ask.startThread(select: boundThreadID == nil)
                selectThread(created.id)
                isComposerFocused = true
            } label: {
                Label("New Thread", systemImage: "plus")
            }

            let visibleThreads = ask.threads.filter { !$0.isArchived }
            if !visibleThreads.isEmpty {
                Divider()
                ForEach(visibleThreads.prefix(15)) { item in
                    Button {
                        selectThread(item.id)
                    } label: {
                        if item.id == thread?.id {
                            Label(item.title, systemImage: "checkmark")
                        } else {
                            Text(verbatim: item.title)
                        }
                    }
                }
            }

            if host?.isLocal != false {
                Divider()
                modelSubmenu
            }

            if let onClearDone {
                Divider()
                Button(action: onClearDone) {
                    Label("Clear Done Agents", systemImage: "checkmark.circle")
                }
            }

            if let thread {
                Divider()
                Button {
                    ask.togglePin(thread.id)
                } label: {
                    Label(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin")
                }
                Button(role: .destructive) {
                    ask.deleteThread(thread.id)
                } label: {
                    Label("Delete Thread", systemImage: "trash")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: thread?.title ?? "New Thread")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: 260, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var modelSubmenu: some View {
        let providerID = thread?.providerID ?? ask.defaultProviderID
        let modelID = thread?.modelID ?? ask.defaultModelID
        let provider = ask.provider(providerID)
        let model = provider?.models.first { $0.id == modelID } ?? provider?.defaultModel
        let effortID = thread?.effortID ?? ask.defaultEffortID ?? model?.defaultEffortID
        let label = model?.title ?? provider?.title ?? "Agent"

        Menu {
            if ask.providers.isEmpty {
                Text(ask.readiness().title)
            }
            ForEach(ask.providers) { p in
                Section(p.title) {
                    if p.isReady {
                        ForEach(p.models) { m in
                            let chosen = p.id == providerID && m.id == model?.id
                            Button {
                                let active = ensureActiveThread()
                                ask.setModel(
                                    providerID: p.id,
                                    modelID: m.id,
                                    effortID: chosen ? effortID : m.defaultEffortID,
                                    for: active.id
                                )
                            } label: {
                                Label(m.title, systemImage: chosen ? "checkmark" : p.symbol)
                            }
                        }
                    } else {
                        Text(p.readiness.title)
                    }
                }
            }
            if let provider, provider.isReady, let model, model.efforts.count > 1 {
                Section("Effort") {
                    ForEach(model.efforts) { effort in
                        Button {
                            let active = ensureActiveThread()
                            ask.setModel(
                                providerID: provider.id, modelID: model.id, effortID: effort.id, for: active.id)
                        } label: {
                            Label(effort.title, systemImage: effort.id == effortID ? "checkmark" : "circle")
                        }
                    }
                }
            }
            Divider()
            Button("Refresh Agents") {
                Task { await ask.refreshProviders() }
            }
            if let onOpenSettings {
                Button("Ask Settings…") { onOpenSettings(.ask) }
            }
        } label: {
            Label("Model · \(label)", systemImage: "cpu")
        }
        .disabled(thread?.isRunning == true)
    }

    // MARK: - Transcript

    /// Hides the first turn's duplicate prompt line ONLY when the header title shows the exact
    /// same single-line prompt without truncation; long, multi-line, or renamed threads keep it visible.
    private func shouldHideFirstPrompt(for turn: BrowserAskTurn, in thread: BrowserAskThread) -> Bool {
        guard turn.id == thread.turns.first?.id else { return false }
        let cleanPrompt = turn.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.contains("\n"), cleanPrompt.count <= 46 else { return false }
        return thread.title.trimmingCharacters(in: .whitespacesAndNewlines) == cleanPrompt
    }

    @ViewBuilder
    private var transcriptArea: some View {
        if let thread, !thread.turns.isEmpty {
            let opensAtTop = !thread.isRunning && thread.turns.count == 1
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(thread.turns) { turn in
                        OrbitAskTurnView(
                            turn: turn,
                            isRemoteHost: thread.hostDeviceID != nil,
                            hidePromptText: shouldHideFirstPrompt(for: turn, in: thread),
                            answer: { approvalID, allowed, path in
                                ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: path)
                            },
                            takeOver: thread.boundTabID != nil ? { ask.takeOver(thread.id) } : nil,
                            retry: turn.id == thread.turns.last?.id ? { ask.retry(turn.id, in: thread.id) } : nil,
                            retryBlocker: ask.sendBlocker(in: thread)
                        )
                    }
                }
                .padding(.horizontal, onCloseDrawer != nil ? 18 : 24)
                .padding(.vertical, 16)
                .frame(maxWidth: Self.readingWidth + 48, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .id(thread.id)
            .transaction { $0.animation = nil }
            .orbitScrollEdgeFade(top: 6, bottom: 16)
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(opensAtTop ? .top : .bottom, for: .initialOffset)
            .defaultScrollAnchor(opensAtTop ? .top : .bottom, for: .sizeChanges)
        } else {
            // Ultra-minimal empty canvas: zero redundant centered text; composer placeholder carries "Ask anything…" with live focus.
            VStack(spacing: 6) {
                if let workspaceName = thread?.workspaceName {
                    Text(verbatim: workspaceName)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Slim Bottom Composer

    private var composerBar: some View {
        VStack(spacing: 6) {
            if let blocker = ask.blocker(in: thread), blocker != .checking {
                HStack(spacing: 8) {
                    Text(verbatim: blocker.guidance ?? blocker.title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let onOpenSettings {
                        Button("Settings") { onOpenSettings(.ask) }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: Self.readingWidth)
            }

            if let page = ask.attachedPage(for: thread?.id) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text(verbatim: page.displayTitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        ask.setAttachedPage(nil, for: thread?.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: Self.readingWidth)
            }

            if let turn = thread?.turns.last, let sources = turn.attachedPage?.sources,
                thread?.hostDeviceID == nil, !turn.state.isRunning, chosen.isEmpty
            {
                comparisonActions(sources, turn: turn).frame(maxWidth: Self.readingWidth)
            }
            if sourceError { Text("A tab changed or is unavailable. Choose tabs again.").font(.caption) }
            if !chosen.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(chosen) { source in
                            Button {
                                chosen.removeAll { $0.id == source.id }
                                sourceError = false
                            } label: {
                                Label(source.title, systemImage: "xmark.circle").lineLimit(1).frame(maxWidth: 160)
                            }.help("Remove from comparison without closing this tab")
                        }
                    }.font(.caption).disabled(reading)
                }.frame(maxWidth: Self.readingWidth)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if reading {
                    ProgressView().controlSize(.small)
                } else if model != nil && thread?.hostDeviceID == nil {
                    sourceMenu
                }
                TextField(
                    (thread?.turns.isEmpty ?? true) ? "Ask anything…" : "Follow up…",
                    text: draftBinding,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineLimit(1...5)
                .focused($isComposerFocused)
                .onSubmit(submitOrStop)

                Button(action: submitOrStop) {
                    let isStop = thread?.isRunning == true && trimmedPrompt.isEmpty && chosen.isEmpty && showsStop
                    Image(systemName: isStop ? "stop.fill" : "arrow.up")
                        .accessibilityLabel(isStop ? "Stop" : "Send")
                        .font(.system(size: isStop ? 9 : 11, weight: .semibold))
                        .foregroundStyle(
                            isStop || canSend ? (colorScheme == .dark ? Color.black : Color.white) : .secondary
                        )
                        .frame(width: 24, height: 24)
                        .background(
                            isStop || canSend
                                ? (colorScheme == .dark ? Color.white.opacity(0.9) : Color.black.opacity(0.85))
                                : Color.primary.opacity(0.08),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(
                    !(canSend || (thread?.isRunning == true && trimmedPrompt.isEmpty && chosen.isEmpty && showsStop)))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: Self.readingWidth)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isComposerFocused
                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.55 : 0.45)
                            : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10),
                        lineWidth: isComposerFocused ? 1.0 : 0.5
                    )
            )
            .background {
                if thread?.isRunning == true {
                    Button("Stop") {
                        if let thread, let turn = thread.runningTurn {
                            ask.stop(thread.id, turn: turn.id)
                        }
                    }
                    .keyboardShortcut(".", modifiers: .command)
                    .hidden()
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(colorScheme == .dark ? Color(white: 0.09) : Color.white)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07))
            .frame(height: 0.5)
    }

    private func submitOrStop() {
        if thread?.isRunning == true, trimmedPrompt.isEmpty, chosen.isEmpty {
            if let thread, let turn = thread.runningTurn {
                ask.stop(thread.id, turn: turn.id)
            }
            return
        }
        guard canSend else { return }
        let active = ensureActiveThread()
        let suggested =
            chosen.count == 1
            ? String(localized: "What matters on this page?")
            : String(localized: "Compare these tabs. What matters most?")
        let prompt = trimmedPrompt.isEmpty ? suggested : trimmedPrompt
        let picks = chosen
        let last = active.turns.last?.id
        let draft = trimmedPrompt
        let page = ask.attachedPage(for: active.id)
        guard !picks.isEmpty else {
            ask.send(prompt, in: active.id, page: page)
            ask.setDraft("", for: active.id)
            return
        }
        reading = true
        Task { @MainActor in
            defer { reading = false }
            guard active.hostDeviceID == nil, let sources = await model?.readSources(picks), thread?.id == active.id,
                thread?.hostDeviceID == nil, thread?.turns.last?.id == last, draft == trimmedPrompt,
                chosen == picks
            else {
                sourceError = true
                return
            }
            let quote = page ?? active.turns.last?.attachedPage
            var context =
                quote.flatMap { $0.selection != nil ? $0 : nil } ?? BrowserAskPageContext(link: nil, title: "")
            context.sources = sources
            ask.send(prompt, in: active.id, page: context)
            ask.setDraft("", for: active.id)
            chosen = []
            sourceError = false
        }
    }
}

// MARK: - Shared Orbit Ask Turn Components (used by both OrbitAskTabView & OrbitCommandPaletteOverlay)

/// One Ask turn rendered with Typst/Orbit restraint: quiet leading-aligned user prompt line,
/// collapsible `Worked for 3s ›` steps disclosure, bare `OrbitAskMarkdownView` LaTeX prose,
/// quiet inline `Allow` / `Skip` approvals, and a subtle `Memory` footnote only when used.
struct OrbitAskTurnView: View {
    let turn: BrowserAskTurn
    var isRemoteHost: Bool = false
    var hidePromptText: Bool = false
    var bodyFontSize: CGFloat = 13.5
    let answer: (UUID, Bool, String?) -> Void
    var takeOver: (() -> Void)? = nil
    var retry: (() -> Void)? = nil
    var retryBlocker: String? = nil

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?

    private func receipt(_ title: String, _ text: String, _ address: String?, _ id: UUID?) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: text).font(.system(size: 13, design: .serif)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let address { Text(verbatim: address).lineLimit(2).textSelection(.enabled) }
                if let id, let model, model.askSource(id)?.address == address {
                    Button("Show in tab", systemImage: "arrow.up.forward") {
                        guard model.askSource(id)?.address == address else { return }
                        model.browser.selectTab(id)
                        model.pages.select()
                        model.chrome.dismissCommandPalette()
                        model.askPage(id)?.find(String(text.prefix(120)))
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(title.isEmpty ? "Selected passage" : title, systemImage: "text.quote").lineLimit(1)
        }.font(.caption).foregroundStyle(.secondary)
    }

    private var showsStepsDisclosure: Bool {
        if !turn.steps.isEmpty || !turn.reasoning.isEmpty {
            return true
        }
        if case .failed = turn.state {
            return false
        }
        return turn.workedDurationLabel != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !hidePromptText {
                userPromptLine
            }
            if let page = turn.attachedPage {
                if let quote = page.selection { receipt(page.displayTitle, quote, page.address, page.tabID) }
                ForEach(page.sources ?? []) { source in
                    receipt(source.title, source.excerpt, source.address, source.id)
                }
                if page.selection == nil && page.sources == nil {
                    Label(page.displayTitle, systemImage: "doc.text").lineLimit(1).font(.caption).foregroundStyle(
                        .secondary)
                }
            }

            if showsStepsDisclosure {
                OrbitAskStepsDisclosure(turn: turn)
            }

            if !turn.reply.isEmpty {
                OrbitAskMarkdownView(
                    text: turn.reply,
                    bodyFont: .system(size: bodyFontSize),
                    mathFontSize: bodyFontSize + 1
                )
                .lineSpacing(3.5)
            }

            if !turn.actionReceipts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turn.actionReceipts) { receipt in
                        OrbitAskReceiptRow(receipt: receipt, showsOpenInFinder: !isRemoteHost)
                    }
                }
            }

            if let approval = turn.approval {
                OrbitAskApprovalView(
                    approval: approval,
                    isRemoteHost: isRemoteHost,
                    answer: { allowed, chosenPath in
                        answer(approval.id, allowed, chosenPath)
                    },
                    takeOver: approval.kind == .action ? takeOver : nil
                )
            }

            statusAndFootnotes
        }
    }

    private var displayPrompt: String {
        if let range = turn.prompt.range(of: "\n\n<!--orbit-context-->") {
            return String(turn.prompt[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return turn.prompt
    }

    private var userPromptLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: displayPrompt)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)
                .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var statusAndFootnotes: some View {
        switch turn.state {
        case .running:
            if turn.reply.isEmpty, turn.approval == nil, turn.steps.isEmpty {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.8)
                    Text("Thinking…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red.opacity(0.85))
                    Text(verbatim: message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
                if let retry {
                    Button("Retry", action: retry)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .disabled(retryBlocker != nil)
                }
            }
        case .stopped, .redirected:
            Text(verbatim: turn.state.title)
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
        case .done:
            EmptyView()
        }

        if !turn.memoryReceipts.isEmpty {
            OrbitAskMemoryFootnote(turn: turn)
        }
    }
}

/// Quiet collapsible `Worked for 3s ›` / `Using <tool> ›` disclosure for Ask steps & reasoning.
struct OrbitAskStepsDisclosure: View {
    let turn: BrowserAskTurn

    @State private var isExpanded: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool { isExpanded ?? turn.state.isRunning }
    private var hasDetails: Bool { !turn.steps.isEmpty || !turn.reasoning.isEmpty }

    private var summary: String {
        if turn.state.isRunning, let step = turn.steps.last(where: { !$0.isFinished }) {
            return "Using \(step.toolName)"
        }
        if let worked = turn.workedDurationLabel {
            return worked
        }
        let count = turn.steps.count
        if count == 0 { return "Reasoning" }
        return count == 1 ? "1 step" : "\(count) steps"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                guard hasDetails else { return }
                let animation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.16)
                withAnimation(animation) {
                    isExpanded = !expanded
                }
            } label: {
                HStack(spacing: 4) {
                    if turn.state.isRunning {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                    }
                    Text(verbatim: summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    if hasDetails {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded, hasDetails {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turn.steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            stepStatusGlyph(step)
                                .frame(width: 10, height: 10)
                            Text(verbatim: step.toolName)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.8))
                            if let detail = step.detail, !detail.isEmpty {
                                Text(verbatim: detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    if !turn.reasoning.isEmpty {
                        Text(verbatim: turn.reasoning)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, turn.steps.isEmpty ? 0 : 3)
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 1)
                }
                .padding(.leading, 3)
            }
        }
    }

    @ViewBuilder
    private func stepStatusGlyph(_ step: BrowserAskStep) -> some View {
        if step.isError {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.red.opacity(0.8))
        } else if step.isFinished {
            Image(systemName: "checkmark")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.tertiary)
        } else {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.6)
        }
    }
}

/// Quiet inline approval controls (`Allow` / `Skip`, plus workspace folder picker via `NSOpenPanel`).
struct OrbitAskApprovalView: View {
    let approval: BrowserAskApproval
    var isRemoteHost: Bool = false
    let answer: (_ allowed: Bool, _ chosenWorkspacePath: String?) -> Void
    var takeOver: (() -> Void)? = nil

    @State private var showsDetail = false
    @State private var showsRemotePathEntry = false
    @State private var remoteFolderPath = ""
    @Environment(\.colorScheme) private var colorScheme

    private var primaryTitle: String {
        switch approval.kind {
        case .workspaceWrite: "Use folder"
        case .workspaceMissing: "Choose folder…"
        case .action: approval.summary.lowercased().hasPrefix("send") ? "Send" : "Allow"
        }
    }

    private var subtitle: String? {
        if let candidate = approval.candidatePath, !candidate.isEmpty {
            return AskSessionStore.abbreviateHome(candidate)
        }
        if !approval.site.isEmpty { return "\(approval.toolName) · \(approval.site)" }
        return approval.toolName.isEmpty ? nil : approval.toolName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: approval.summary)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if showsDetail, let detail = approval.detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if showsRemotePathEntry || (isRemoteHost && approval.kind == .workspaceMissing) {
                HStack(spacing: 6) {
                    TextField("/Users/you/Projects/app", text: $remoteFolderPath)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .onSubmit(submitRemoteFolder)
                    Button("Allow", action: submitRemoteFolder)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            colorScheme == .dark ? Color.white.opacity(0.9) : Color.black.opacity(0.85),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .disabled(!remoteFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"))
                }
            }

            HStack(spacing: 6) {
                switch approval.kind {
                case .workspaceWrite:
                    primaryButton(primaryTitle) { answer(true, approval.candidatePath) }
                    if isRemoteHost {
                        secondaryButton("Other…") {
                            remoteFolderPath = approval.candidatePath ?? ""
                            showsRemotePathEntry = true
                        }
                    } else {
                        secondaryButton("Other…", action: pickFolderAndAllow)
                    }
                    secondaryButton("Skip") { answer(false, nil) }

                case .workspaceMissing:
                    if !isRemoteHost {
                        primaryButton(primaryTitle, action: pickFolderAndAllow)
                    }
                    secondaryButton("Skip") { answer(false, nil) }

                case .action:
                    primaryButton(primaryTitle) { answer(true, nil) }
                    if approval.detail != nil {
                        secondaryButton(showsDetail ? "Hide" : "Details") { showsDetail.toggle() }
                    }
                    if let takeOver {
                        secondaryButton("Take Over", action: takeOver)
                    }
                    secondaryButton("Skip") { answer(false, nil) }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.90) : Color.black.opacity(0.85),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func pickFolderAndAllow() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Project Folder"
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let candidate = approval.candidatePath {
            panel.directoryURL = URL(fileURLWithPath: candidate, isDirectory: true).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        answer(true, url.path)
    }

    private func submitRemoteFolder() {
        let path = remoteFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") else { return }
        answer(true, path)
    }
}

/// One-line receipt for resolved approvals or workspace bindings.
private struct OrbitAskReceiptRow: View {
    let receipt: BrowserAskActionReceipt
    let showsOpenInFinder: Bool

    private var symbol: String {
        switch receipt.outcome {
        case .allowed: "checkmark"
        case .skipped: "minus"
        case .createdWorkspace: "folder.badge.plus"
        case .boundWorkspace: "folder"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(verbatim: receipt.summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail = receipt.detail, !detail.isEmpty {
                Text(verbatim: "· \(detail)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if showsOpenInFinder, let folderPath = receipt.folderPath {
                Button("Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([
                        URL(fileURLWithPath: folderPath, isDirectory: true)
                    ])
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Quiet `Memory` footnote shown ONLY when a turn actually received notes from memory.
struct OrbitAskMemoryFootnote: View {
    let turn: BrowserAskTurn

    @State private var isPresented = false
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var label: String {
        let count = turn.memoryReceipts.count
        return count == 1 ? "Memory · 1 note" : "Memory · \(count) notes"
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Text(verbatim: label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(turn.memoryReceipts) { receipt in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: receipt.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(verbatim: "\(receipt.scopeLabel) · \(receipt.matchReason)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            if let excerpt = receipt.excerpt, !excerpt.isEmpty {
                                Text(verbatim: excerpt)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.primary.opacity(0.82))
                                    .lineLimit(4)
                                    .textSelection(.enabled)
                                HStack(spacing: 8) {
                                    Button("Reveal in Finder") {
                                        let url = MemoryVault.defaultRootDirectory.appending(path: receipt.filePath)
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)

                                    if turn.remoteMessageID == nil, let spaceID = turn.spaceID {
                                        Button("Forget") {
                                            Task {
                                                guard let memory = ohm?.activate().memory else { return }
                                                memory.access = BrowserMemoryAccess(spaceID: spaceID, isPrivate: false)
                                                await memory.forget(blockID: receipt.id)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.red.opacity(0.8))
                                    }
                                }
                                .padding(.top, 2)
                            } else {
                                Text(receipt.excerpt == nil ? "Stored on paired Mac" : "Forgotten")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if receipt.id != turn.memoryReceipts.last?.id {
                            Divider()
                        }
                    }
                }
                .padding(14)
            }
            .frame(width: 280)
            .frame(maxHeight: 280)
        }
    }
}

/// Quiet host switcher rendered ONLY when at least one linked Mac is online via Device Link.
struct OrbitAskHostMenu: View {
    let ask: AskSessionStore
    let selectedHostID: UUID?
    var isDisabled: Bool = false
    let onSelect: (UUID?) -> Void

    private var selectedHost: BrowserAskHost? {
        ask.hosts.first { $0.id == selectedHostID } ?? ask.hosts.first
    }

    var body: some View {
        Menu {
            ForEach(ask.hosts) { candidate in
                Button {
                    onSelect(candidate.id)
                } label: {
                    HStack {
                        Text(
                            verbatim: candidate.isLocal
                                ? candidate.name : "\(candidate.name)\(candidate.isReachable ? "" : " (Offline)")")
                    }
                }
                .disabled(!candidate.isReachable && candidate.id != selectedHost?.id)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selectedHost?.symbol ?? "desktopcomputer")
                    .font(.system(size: 10.5))
                Text(verbatim: selectedHost?.name ?? "This Mac")
                    .font(.system(size: 11.5))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isDisabled)
    }
}
