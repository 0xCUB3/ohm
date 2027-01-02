import SwiftUI

/// Every agent of every unlocked Space, on every Mac and this device, in one list.
struct VersoAgentsView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var isFront = true
    var isAtRoot: Binding<Bool>? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The requests answered here, kept until their receipts were on screen for a moment.
    @State private var answered: [VersoRequest] = []
    @State private var historyPath: [Bool] = []
    @State private var didAppear = false

    private var showsComposer: Bool { isFront && model.canChat && model.shownChatID == nil }

    // MARK: - Body

    var body: some View {
        NavigationStack(path: $historyPath) {
            Group {
                if let ask = model.askStore, model.hasChatBackend {
                    list(AskFeed(in: ask, answered: answered), in: ask)
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            if showsComposer {
                                VersoComposer(model: model, run: nil)
                            }
                        }
                        .navigationDestination(for: Bool.self) { _ in VersoHistory(model: model, ask: ask) }
                } else if let deviceLink = ohm?.intelligence?.deviceLink {
                    OrbitMobileAskPairingPrompt(deviceLink: deviceLink)
                }
            }
            .navigationTitle(AgentTerminology.shared.title).toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                if horizontalSizeClass != .regular {
                    ToolbarItem(placement: .topBarTrailing) { VersoPageButton(model: model) }
                        .sharedBackgroundVisibility(.hidden)
                }
            }
        }
        .geometryGroup()
        .transaction { if !didAppear { $0.disablesAnimations = true } }
        .onAppear { DispatchQueue.main.async { didAppear = true } }
        .modifier(OrbitMobilePicturePresenter())
        .onChange(of: historyPath.isEmpty, initial: true) { _, atRoot in isAtRoot?.wrappedValue = atRoot }
        // Each page is offered to a new run again, even after it was taken out over another.
        .task(id: [isFront ? model.shownSpaceID : nil, isFront ? model.shownWebTabID : nil]) {
            guard isFront else { return }
            ohm?.activate()
            model.compose(to: nil)
        }
    }

    // MARK: - Actions - Subviews

    private func list(_ feed: AskFeed, in ask: AskSessionStore) -> some View {
        List {
            if !feed.requests.isEmpty || !feed.reviews.isEmpty {
                Section("Waiting on you") {
                    ForEach(feed.requests) { request in
                        VersoRequestRow(model: model, request: request, ask: ask, answered: $answered)
                    }
                    ForEach(feed.reviews) { VersoActiveRow(model: model, run: $0, ask: ask, needsReview: true) }
                }
            }
            if !feed.active.isEmpty {
                Section("Active") {
                    ForEach(feed.active) { VersoActiveRow(model: model, run: $0, ask: ask) }
                }
            }
            if !feed.recent.isEmpty || feed.hasOlder {
                Section("Recent") {
                    ForEach(feed.recent) { VersoRecentRow(model: model, run: $0, ask: ask) }
                    if feed.hasOlder {
                        NavigationLink("All Chats", value: true).versoRow()
                    }
                }
            }
        }
        .listStyle(.plain).scrollDismissesKeyboard(.interactively)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: feed.ids)
        .overlay {
            let title: LocalizedStringKey = AgentTerminology.shared.clankerMode ? "No Clankers" : "No Agents"
            let isEmpty = feed.ids.allSatisfy(\.isEmpty) && !feed.hasOlder
            if isEmpty { ContentUnavailableView(title, systemImage: "sparkles") }
        }
    }
}

// MARK: - Rows

/// A yes or no a run waits for, with all that it is about above the buttons, and then what its Mac said.
private struct VersoRequestRow: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let request: VersoRequest
    let ask: AskSessionStore
    @Binding var answered: [VersoRequest]
    @AppStorage(AskChatRowStyle.storageKey) private var chatRowStyle = AskChatRowStyle.standard

    private var run: BrowserAskThread { request.run }
    /// The exact command, address or values, all of them.
    private var words: String {
        let approval = request.details
        let fields = approval.fieldDiffs.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        return ([approval.site, approval.detail ?? ""] + fields).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        OrbitProviderIcon(
                            providerID: run.providerID ?? run.turns.last?.providerID, size: 16,
                            monochrome: chatRowStyle.usesMonochromeIcons)
                        Text(verbatim: OrbitAgentInsight.title(run.title))
                        Spacer(minLength: 4)
                        Text(verbatim: ask.place(of: run) ?? "")
                    }
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    Text(verbatim: request.approval.summary).font(.headline).multilineTextAlignment(.leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if !words.isEmpty {
                ScrollView { Text(verbatim: words).frame(maxWidth: .infinity, alignment: .leading) }
                    .font(.footnote.monospaced()).scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 132).fixedSize(horizontal: false, vertical: true)
            }
            VersoRequestActions(model: model, ask: ask, request: request) {
                if !answered.contains(where: { $0.id == request.id }) { answered.append(request) }
            }
        }
        .font(.subheadline)
        .versoRow()
        .modifier(
            VersoRunActions(model: model, run: run, ask: ask, setAside: request.isAside ? nil : { request.notNow() })
        )
        .task(id: request.standing) {
            guard case .confirmed = request.standing, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            answered.removeAll { $0.id == request.id }
        }
    }

    private func open() { model.open(run: run.id) }
}

/// A banner can defer a request, but only the feed can decline it. Both wait for the same receipt.
struct VersoRequestActions: View {
    // MARK: - Types

    enum Surface {
        case feed
        case banner(fits: Bool)
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let ask: AskSessionStore
    let request: VersoRequest
    var surface: Surface = .feed
    let remember: () -> Void

    private var approves: Bool {
        switch surface {
        case .feed: request.approval.takesYesOrNo
        case .banner(let fits): fits && request.approval.takesYesOrNo && request.approval.fieldDiffs.isEmpty
        }
    }

    // MARK: - Body

    var body: some View {
        switch request.standing {
        case .asking, .failed:
            if case .failed(let message) = request.standing {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(OhmStatusTone.danger.color)
            }
            HStack(spacing: 8) {
                if case .banner = surface { Button("Not Now", action: request.notNow) }
                Spacer(minLength: 0)
                if case .feed = surface, approves { Button("Don’t Allow") { answer(false) } }
                Button(approves ? "Approve" : "Review") {
                    if approves { answer(true) } else { model.open(run: request.run.id) }
                }
                .buttonStyle(.borderedProminent)
            }
            .buttonStyle(.bordered)
        case .sending:
            HStack(spacing: 6) {
                OrbitQuietProgressRing(size: 12)
                if let host = request.run.hostDeviceID {
                    Text("Waiting for \(ask.hostName(for: host))…")
                } else {
                    Text("Sending…")
                }
            }
            .foregroundStyle(.secondary)
        case .confirmed(let allowed):
            Label(allowed ? "Allowed" : "Not allowed", systemImage: allowed ? "checkmark.circle" : "xmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func answer(_ allowed: Bool) {
        remember()
        request.answer(allowed: allowed, in: ask)
    }
}

/// A run at work: what it does this moment, its screen and its subagents. Or one that waits for more than a yes.
private struct VersoActiveRow: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let run: BrowserAskThread
    let ask: AskSessionStore
    var needsReview = false

    // MARK: - Body

    var body: some View {
        let agents = ask.visibleSubagents(of: run.id).filter(\.isActive)
        let title = OrbitAgentInsight.title(run.title)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: open) {
                    OrbitAgentLiveChatContent(
                        thread: run, ask: ask, title: title.isEmpty ? String(localized: "New Chat") : title,
                        agentCount: agents.count, iconSize: 28, spacing: 10, titleSpacing: 2, timerFont: .footnote,
                        activityFont: .subheadline
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if model.canDrive(run: run.id) {
                    VersoLiveThumbnail(run: run, ask: ask) { model.go(.drive(run.id)) }
                }
                if needsReview {
                    Button("Review", action: open).buttonStyle(.bordered)
                } else if let stop {
                    Button("Stop", systemImage: "stop.fill", action: stop)
                        .labelStyle(.iconOnly).font(.caption.weight(.bold))
                        .foregroundStyle(OhmStatusTone.danger.color)
                        .frame(width: 32, height: 32).glassEffect(.regular.interactive(), in: .circle)
                        .contentShape(.circle.inset(by: -6)).buttonStyle(.plain)
                }
            }
            ForEach(agents) { agent in
                Button(action: { model.open(run: agent.childThreadID) }) {
                    OrbitAgentLiveSubagentContent(
                        item: agent, child: ask.visibleThread(agent.childThreadID), ask: ask, iconSize: 16, spacing: 8,
                        timerFont: nil
                    )
                    .font(.footnote).frame(minHeight: 30).contentShape(.rect)
                }
                .buttonStyle(.plain).padding(.leading, 38)
            }
        }
        .versoRow(isShown: model.stage == .chat(run.id))
        .modifier(VersoRunActions(model: model, run: run, ask: ask, stop: stop))
    }

    private var stop: (() -> Void)? {
        if run.isRunning { return { ask.stop(run.id) } }
        return ask.canCancelPendingWork(in: run) ? { ask.cancelAllPendingWork(in: run.id) } : nil
    }

    private func open() { model.open(run: run.id) }
}

private struct VersoRecentRow: View {
    let model: MobileBrowserRootModel
    let run: BrowserAskThread
    let ask: AskSessionStore
    var body: some View {
        let isShown = model.stage == .chat(run.id)
        Button(action: { model.open(run: run.id) }) {
            OrbitAskSidebarRowContent(
                snapshot: .from(thread: run, ask: ask, space: model.browser.otherSpace(of: run, in: ask)),
                showHost: true, isSelected: isShown
            )
            .contentShape(.rect)
        }
        .tint(.primary).versoRow(isShown: isShown)
        .modifier(VersoRunActions(model: model, run: run, ask: ask))
    }
}

// MARK: - All Chats

/// Every chat, settled and older ones too, by what was said in it.
private struct VersoHistory: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let ask: AskSessionStore
    @State private var query = ""
    @State private var found: [UUID]?

    // MARK: - Body

    var body: some View {
        let chats = found.map { $0.compactMap(ask.visibleThreadMetadata) } ?? AskFeed.chats(in: ask)
        List(chats) { VersoRecentRow(model: model, run: $0, ask: ask) }
            .listStyle(.plain).overlay { if found?.isEmpty == true { ContentUnavailableView.search(text: query) } }
            .navigationTitle("All Chats").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Chats")
            .task(id: query) {
                if !query.isEmpty, (try? await Task.sleep(for: .milliseconds(200))) == nil { return }
                found = query.isEmpty ? nil : AskFeed.chats(in: ask, matching: query).map(\.id)
            }
    }
}

extension View {
    /// A chat's row in a list. Its ground and its menu's preview share a shape, inside the rim the list would clip.
    func versoRow(isShown: Bool = false) -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(OrbitRowGround(state: isShown ? .selected : .idle, radius: 22))
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .listRowSeparator(.hidden).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}
