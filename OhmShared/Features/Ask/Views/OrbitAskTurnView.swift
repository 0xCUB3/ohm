import OhmCore
import SwiftUI

/// One turn of a chat, on the Mac and on iPhone and iPad. What only one of them offers comes in as an optional closure.
/// It is made again only as what it shows changes, so a reply that streams leaves every turn above it alone.
struct OrbitAskTurnView: View, Equatable {
    // MARK: - Variables

    /// The turn as it is by now.
    let latest: BrowserAskTurn
    let thread: BrowserAskThread
    let ask: AskSessionStore
    /// What Find in Chat marks in the turn, its prompt's places first.
    var found = OrbitAskFound()
    var isCompact = false
    var bodyFontSize: CGFloat = 14
    /// Whether changing a prompt takes the chat back to it, rather than only copying it to the message field.
    var rewinds = false
    /// Puts these words in the chat's message field, ready to be changed and sent.
    let onEditAndResend: (String) -> Void
    var onRevealPath: ((String) -> Void)?
    var onRevealMemoryPath: ((String) -> Void)?
    var onForgetMemory: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
    /// Opens a link in the reply, given the page the reply is about; false for
    /// one only the system opens, such as a mail address.
    var onOpenLink: ((URL, BrowserAskReadPage?) -> Bool)?
    /// Opens an inline file reference; `prefersQuickLook` is true for Option-click.
    var onOpenFileLink: ((ChatFileLink, URL, Bool) -> Void)?
    var onOpenFileInTab: ((ChatFileLink, URL) -> Void)?
    var onQuickLookFile: ((ChatFileLink, URL) -> Void)?

    /// Opens another chat, in its own Space.
    var onOpenChat: ((UUID) -> Void)?
    /// Reports this turn, or, for a chat that touched a private or locked Space, a problem without one.
    var onReportProblem: ((BrowserAskTurn?) -> Void)?

    @Environment(\.orbitAskPace) private var pace
    @Environment(\.orbitAskFileOpener) private var fileOpener
    @State private var isActionCopied = false
    @State private var isHostCommandCopied = false
    @State private var accessRequestNote: String?

    private var turn: BrowserAskTurn { latest }
    private var isRemoteHost: Bool { thread.hostDeviceID != nil }
    private var isRemoteTurn: Bool { isRemoteHost || turn.remoteMessageID != nil }
    private var offloadedMacName: String? {
        guard turn.host?.isOffloaded == true, let deviceID = turn.host?.deviceID else { return nil }
        return ask.hostName(for: deviceID)
    }
    nonisolated private var isLast: Bool { latest.id == thread.turns.last?.id }
    /// Whether the panel below the last turn already lists the chats still at work for this one.
    private var panelListsSubagents: Bool {
        isLast && turn.steps.contains { $0.delegated != nil } && ask.subagentSummary(for: thread.id).showsPanel
    }

    private var editAction: OrbitAskTextAction {
        rewinds
            ? OrbitAskTextAction(title: String(localized: "Edit from Here"), symbol: "pencil", perform: rewind)
            : OrbitAskTextAction(title: String(localized: "Edit and Resend"), symbol: "pencil", perform: editAndResend)
    }

    private func isRemoteAccessPermissionError(_ message: String) -> Bool {
        guard isRemoteHost else { return false }
        return message.contains("Run Agents & Tabs")
            || message.contains("Run Ask & Tabs")
            || message.contains("Tabs Only")
            || message.contains("Tabs & Read Agents")
            || message.contains("Tabs & Read Ask")
            || (message.hasPrefix("Requires ") && message.contains(" access"))
    }

    private func retry() {
        ask.retry(turn.id, in: thread.id)
    }

    /// Goes on from here in a chat of its own, and opens it.
    private func fork() {
        guard let forked = ask.forkThread(thread.id, upToTurnID: turn.id) else { return }
        if let onOpenChat { onOpenChat(forked.id) } else { ask.show(forked.id) }
    }

    /// Takes the chat back to before the prompt, which goes to the message field. An Undo brings all of it back.
    private func rewind() {
        guard let backup = ask.rewind(thread.id, before: turn.id) else { return }
        onEditAndResend(turn.displayPrompt)
        let undo = BrowserNoticeAction(title: String(localized: "Undo")) {
            [ask, onEditAndResend, threadID = thread.id] in
            guard ask.undoRewind(backup, in: threadID) else {
                BrowserNoticeCenter.shared.post(
                    .failure(String(localized: "Can’t undo, because this chat has moved on.")))
                return
            }
            onEditAndResend(backup.draft)
        }
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: String(localized: "Rewound to Earlier Message"), systemImage: "arrow.uturn.backward",
                action: undo))
    }

    /// Puts the prompt back in the message field. What the person was writing there can be had back.
    private func editAndResend() {
        let displaced = ask.restoreForEditing(turn, in: thread.id)
        onEditAndResend(turn.displayPrompt)
        guard let displaced else { return }
        let undo = BrowserNoticeAction(title: String(localized: "Undo")) {
            [ask, onEditAndResend, threadID = thread.id] in
            ask.restoreComposerBackup(displaced, for: threadID)
            onEditAndResend(displaced.draft)
        }
        BrowserNoticeCenter.shared.post(
            BrowserNotice(message: String(localized: "Draft Replaced"), systemImage: "pencil", action: undo))
    }

    // MARK: - Actions - Comparing

    /// What the closures do goes by the chat and the turn, which are the same where these are.
    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.isLast == other.isLast && one.isCompact == other.isCompact && one.bodyFontSize == other.bodyFontSize
            && one.rewinds == other.rewinds && one.thread.isRunning == other.thread.isRunning
            && one.thread.hasSameTurnHeader(as: other.thread) && one.found == other.found && one.latest == other.latest
    }

    // MARK: - Body

    var body: some View {
        let hasReply = pace?.hasReply(turn) ?? !turn.reply.isEmpty
        // A reply that took no steps takes the place of its "Working" line, rather than losing it from above as it ends.
        let work = OrbitAskWorkSummary.withoutSilentSteps(turn)
        let showsTimeline = work.hasWorkLog || (turn.state.isRunning && !hasReply)
        VStack(alignment: .leading, spacing: 14) {
            if let wake = turn.wakeNotification {
                OrbitAskSystemWakeRow(wake: wake, startedAt: turn.startedAt)
            } else {
                OrbitAskPromptView(
                    turn: turn, isRemote: isRemoteTurn, found: found, isCompact: isCompact, fontSize: bodyFontSize,
                    edit: editAction, canEdit: !rewinds || !thread.isRunning)
            }

            if showsTimeline {
                OrbitAskWorkTimelineView(
                    turn: work, hasReply: hasReply, bodyFontSize: bodyFontSize, actions: stepActions,
                    showsCollapsedDelegatedRows: !panelListsSubagents)
            }

            if !turn.actionReceipts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turn.actionReceipts) { receipt in
                        OrbitAskReceiptRow(
                            receipt: receipt,
                            onRevealPath: isRemoteTurn ? nil : onRevealPath
                        )
                    }
                }
            }

            if hasReply {
                OrbitAskHoverActions(alignment: .leading, spacing: 6, height: 24, isKept: isActionCopied) {
                    OrbitAskReplyView(turn: turn, fontSize: bodyFontSize)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .environment(\.orbitAskSource, OrbitAskSource(.reply, of: turn))
                        .environment(\.orbitAskTextActions, turn.state.isRunning ? [] : [forkAction])
                        .environment(
                            \.orbitAskFound,
                            found.current == nil
                                ? found
                                : found.after(
                                    turn.isSystemWake
                                        ? 0 : OrbitAskTextView.places(of: found.words, in: turn.displayPrompt).count))

                    #if os(macOS)
                        if !isRemoteTurn {
                            OrbitAskMadeFilesView(turn: turn, workspacePath: thread.workspacePath)
                        }
                    #endif
                } actions: {
                    // Laid out from the start, so the reply doesn't move when it finishes.
                    replyActionRow
                        .opacity(turn.state.isRunning ? 0 : 1)
                        .allowsHitTesting(!turn.state.isRunning)
                        .accessibilityHidden(turn.state.isRunning)
                }
            }

            // The Mac asks above the message field instead.
            #if os(iOS)
                if let approval = turn.approval {
                    OrbitApprovalCard(approval: approval, thread: thread, ask: ask).id(approval.id)
                }
            #endif

            if turn.state.isRunning, let offloadedMacName {
                Text("On \(offloadedMacName)")
                    .font(.orbitAsk(11.5, iOS: .caption))
                    .foregroundStyle(.secondary)
            }

            statusAndFootnotes(showsTimeline: showsTimeline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(
            \.openURL,
            OpenURLAction { url in
                // A file from a paired Mac is fetched through the file opener; local files go to `onOpenLink` first so
                // PDFs and documents open inside Ohm (with `#page=N` intact) rather than only revealing in Finder.
                if let fileLink = ChatFileLink(url: url), let fileOpener, let hostFiles {
                    fileOpener.open(fileLink, from: hostFiles, fromRow: false)
                    return .handled
                }
                if (onOpenLink ?? ask.openLink)?(url, turn.citedPage) == true {
                    return .handled
                }
                if let fileLink = ChatFileLink(url: url),
                    let resolved = ChatFileLink.resolve(fileLink.path, in: thread.workspacePath)
                {
                    onRevealPath?(resolved)
                    return .handled
                }
                return .systemAction
            }
        )
        .environment(\.orbitAskVisualHost, visualHost)
        .environment(\.orbitAskHostFiles, hostFiles)
        .environment(\.orbitAskLinks, ask.links(of: turn, in: thread))
        .environment(
            \.orbitAskFileLinkActions,
            onOpenFileLink.map { open in
                OrbitAskFileLinkActions(
                    workspacePath: thread.workspacePath,
                    isRemote: isRemoteTurn,
                    open: open,
                    openInTab: onOpenFileInTab,
                    quickLook: onQuickLookFile ?? { link, url in open(link, url, true) })
            }
        )
        .environment(\.orbitAskPace, pace?.isComing(turn) == true ? pace : nil)
        .onChange(of: latest, initial: true) { pace?.follow(latest) }
    }

    private var stepActions: OrbitAskStepActions {
        let openLink = onOpenLink ?? ask.openLink
        return OrbitAskStepActions(
            folder: thread.workspacePath,
            work: { [ask, id = thread.id] in await ask.work(of: $0, in: id) },
            openPage: { [spaceID = turn.spaceID ?? thread.spaceID] page in
                guard let address = page.address, let url = URL(string: address) else { return }
                _ = openLink?(url, BrowserAskReadPage(address: address, tabID: page.tabID, spaceID: spaceID))
            },
            openLink: { _ = openLink?($0, nil) },
            revealPath: isRemoteTurn ? nil : onRevealPath,
            revealMemoryPath: isRemoteTurn ? nil : onRevealMemoryPath,
            forgetMemory: isRemoteTurn ? nil : onForgetMemory,
            ask: ask, openChat: onOpenChat)
    }

    private var hostFiles: OrbitAskHostFiles? {
        guard isRemoteTurn else { return nil }
        let id = turn.host?.deviceID ?? thread.hostDeviceID
        let mac = ask.deviceLink.pairedMacs.first { $0.id == id }
        return OrbitAskHostFiles(
            ask: ask, chat: id == thread.hostDeviceID ? AskFileCache.Chat(thread) : nil, macName: mac?.name,
            isReachable: mac?.isReachable == true, isRunning: turn.state.isRunning)
    }

    private var visualHost: OrbitAskVisualHost {
        let turn = turn
        return OrbitAskVisualHost(
            isStreaming: turn.state.isRunning, turnID: turn.id, states: turn.visualStates,
            remember: { [weak ask, threadID = thread.id, turnID = turn.id] key, state in
                ask?.rememberVisual(state, key: key, turnID: turnID, threadID: threadID)
            }, ask: onEditAndResend,
            // Asked only where a visual failed, since what is typed in the message field changes the answer.
            retry: {
                guard isLast, ask.sendBlocker(in: thread) == nil else { return nil }
                return { retry() }
            },
            videoPage: { OrbitAskVideoMoment.page(in: turn.reply, attached: turn.citedPage?.address) })
    }

    // MARK: - Subviews - Reply Actions & Status

    private var replyActionRow: some View {
        #if os(iOS)
            HStack(spacing: 0) {
                OrbitCopyButton(text: turn.reply) { isActionCopied = $0 }
                forkButton
                // Touch has no pointer to bring the rest out over an older reply, which stays quiet.
                if isLast { moreReplyActions }
                Spacer(minLength: 0)
            }
            .padding(.leading, -16)
            .padding(.vertical, -8)
        #else
            HStack(spacing: 8) {
                OrbitCopyButton(text: turn.reply) { isActionCopied = $0 }
                forkButton
                moreReplyActions
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        #endif
    }

    private var forkAction: OrbitAskTextAction {
        OrbitAskTextAction(title: String(localized: "Fork from Here"), symbol: "arrow.triangle.branch", perform: fork)
    }

    private var forkButton: some View {
        Button(action: fork) { actionSymbol(forkAction.symbol) }
            .buttonStyle(.plain)
            .help("Fork from This Response")
            .accessibilityLabel("Fork from This Response")
    }

    @ViewBuilder
    private var moreReplyActions: some View {
        #if os(iOS)
            ShareLink(item: turn.reply) { actionSymbol("square.and.arrow.up") }
                .buttonStyle(.plain)
                .accessibilityLabel("Share")
        #endif
        let speaker = OrbitAskSpeaker.shared
        let isReading = speaker.turnID == turn.id
        let canReadAloud = isReading || !turn.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Button {
            speaker.toggle(turn.id, reading: turn.reply)
        } label: {
            actionSymbol(isReading ? "stop.fill" : "speaker.wave.2")
        }
        .buttonStyle(.plain)
        .disabled(!canReadAloud)
        .opacity(canReadAloud ? 1 : 0.4)
        .help(isReading ? "Stop Reading" : "Read Aloud")
        .accessibilityLabel(isReading ? "Stop Reading" : "Read Aloud")
        let end = turn.finishedAt ?? turn.startedAt
        Text(verbatim: end.formatted(date: .omitted, time: .shortened))
            .font(.orbitAsk(11.5, iOS: .caption))
            .foregroundStyle(Color.primary.opacity(0.64))
            .monospacedDigit()
            .help(
                [turn.modelTitle, end.formatted(date: .abbreviated, time: .standard)].compactMap(\.self)
                    .joined(separator: " · "))
    }

    private func actionSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
            .foregroundStyle(.secondary)
            #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            #else
                .padding(.horizontal, 4)
                .frame(minHeight: 22)
                .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
            #endif
    }

    @ViewBuilder
    private func statusAndFootnotes(showsTimeline: Bool) -> some View {
        switch turn.state {
        case .running:
            if turn.isReconnecting { quietProgress("Reconnecting…") }
        case .done:
            EmptyView()
        case .failed(let message):
            let isRemoteAccessError = isRemoteAccessPermissionError(message)
            let failure = AskFailure(message)
            let agentName =
                ask.provider(turn.providerID ?? thread.providerID, for: thread.hostDeviceID)?.title
                ?? String(localized: "The agent")
            let remoteHostName = isRemoteHost ? ask.hostName(for: thread.hostDeviceID) : nil
            let failureText = isRemoteAccessError ? message : failure.sentence(naming: agentName, on: remoteHostName)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.orbitAsk(11.5, iOS: .caption))
                        .foregroundStyle(OhmStatusTone.danger.color)
                    Text(verbatim: failureText)
                        .font(.orbitAsk(12, iOS: .caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .help(failure.details)
                        .contextMenu {
                            Button("Copy Details", systemImage: "doc.on.doc") {
                                OrbitAskMarkdownView.copyString(failure.details)
                            }
                            .labelStyle(.titleAndIcon)
                        }
                }
                if isRemoteAccessError, let hostID = thread.hostDeviceID {
                    remoteAccessRequest(of: hostID)
                } else {
                    HStack(spacing: 8) {
                        remedyButton(for: failure)
                        if isLast, failure.remedy != .signIn, let onReportProblem {
                            Button("Report a Problem") { onReportProblem(ask.canReport(thread) ? turn : nil) }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                        }
                    }
                }
            }
        case .stopped:
            if isLast, ask.isAboutToResume(turn, in: thread, at: .now) {
                // Its Mac goes on by itself in a few seconds. Continue is for when it doesn't.
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    if ask.isAboutToResume(turn, in: thread, at: context.date) {
                        quietProgress("Picking up where it left off…")
                    } else {
                        stopped(showsTimeline: showsTimeline)
                    }
                }
            } else if !showsTimeline || isLast {
                stopped(showsTimeline: showsTimeline)
            }
        case .redirected:
            if !showsTimeline {
                Text(verbatim: turn.state.title)
                    .font(.orbitAsk(11.5, iOS: .caption))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func quietProgress(_ words: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            OrbitQuietProgressRing(size: 11)
            Text(words)
        }
        .font(.orbitAsk(12, iOS: .caption))
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func stopped(showsTimeline: Bool) -> some View {
        HStack(spacing: 8) {
            if !showsTimeline || turn.endedByQuit {
                Text(turn.endedByQuit ? "Interrupted when Ohm quit" : "You stopped")
                    .font(.orbitAsk(11.5, iOS: .caption))
                    .foregroundStyle(.tertiary)
            }
            if isLast {
                if turn.endedByQuit {
                    againButton("Continue") { ask.continueTurn(turn.id, in: thread.id) }
                } else {
                    againButton("Retry", action: retry)
                }
            }
        }
    }
}

// MARK: - System Wake Row

/// Quiet horizontal divider rendered in place of a user bubble for automated wake turns.
private struct OrbitAskSystemWakeRow: View, Equatable {
    // MARK: - Variables

    let wake: AskWakeNotification
    let startedAt: Date

    private var label: String {
        let fallback: String =
            switch wake.source {
            case .delegatedTask: String(localized: "Delegated task finished")
            case .backgroundTask: String(localized: "Background activity updated")
            case .monitor: String(localized: "Monitor update")
            case .download: String(localized: "Download finished")
            case .scheduledTask: String(localized: "Scheduled task")
            case .system: String(localized: "Background activity updated")
            }
        return AskSessionStore.cleanPlainSummary(from: wake.summary, fallback: fallback, maxLength: 140)
    }

    // MARK: - Actions - Comparing

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.wake == other.wake && one.startedAt == other.startedAt
    }

    // MARK: - Body

    var body: some View {
        let timestamp = startedAt.formatted(date: .omitted, time: .shortened)
        OrbitAskEventDivider(label: label, symbol: wake.source.symbol)
            .help("\(label) · \(timestamp)")
            .accessibilityLabel(Text(verbatim: "\(label), \(timestamp)"))
    }
}

// MARK: - Prompt

/// What the person asked, with what went along.
private struct OrbitAskPromptView: View, Equatable {
    // MARK: - Static Variables

    /// How much of a long prompt shows until it is opened. One not twice as tall shows whole.
    private static let foldedHeight: CGFloat = 176

    // MARK: - Variables

    let turn: BrowserAskTurn
    let isRemote: Bool
    let found: OrbitAskFound
    let isCompact: Bool
    let fontSize: CGFloat
    let edit: OrbitAskTextAction
    /// Whether the prompt can be changed now, which going back to it can't while the chat runs.
    let canEdit: Bool

    @Environment(\.orbitAskHoldPlace) private var holdPlace
    @Environment(\.orbitAskQuoting) private var quoting
    @Environment(\.orbitAskPlaces) private var places
    @Environment(\.colorScheme) private var colorScheme
    @State private var isCopied = false

    private var isOpen: Bool { places?.isOpen("prompt", of: turn.id) == true }

    // MARK: - Actions - Comparing

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.turn.id == other.turn.id && one.turn.prompt == other.turn.prompt
            && one.turn.startedAt == other.turn.startedAt && one.turn.quotes == other.turn.quotes
            && one.turn.attachedPage == other.turn.attachedPage && one.turn.attachments == other.turn.attachments
            && one.isRemote == other.isRemote && one.found == other.found
            && one.isCompact == other.isCompact && one.fontSize == other.fontSize
            && one.edit.title == other.edit.title && one.canEdit == other.canEdit
    }

    // MARK: - Body

    var body: some View {
        OrbitAskHoverActions(alignment: .trailing, spacing: 5, height: 18, isKept: isCopied) {
            if let page = turn.attachedPage {
                contextPill(page)
            }
            // Where the files are, their pictures show as pictures (including drawings kept on this device).
            let pictures = turn.attachments.filter { $0.isImage && (!isRemote || !$0.path.isEmpty) }
            let files = turn.attachments.filter { !pictures.contains($0) }
            if !pictures.isEmpty {
                OrbitAskViewedImagesView(
                    images: pictures.map { OrbitAskPictureItem(name: $0.filename, source: $0.path) },
                    maxHeight: 96, singleMaxHeight: 120, spacing: 6
                )
                .environment(\.orbitAskHostFiles, nil)
            }
            ForEach(turn.elements) { element in
                pill(element.title, symbol: "chevron.left.forwardslash.chevron.right").help(element.place)
            }
            if !files.isEmpty {
                Label(files.map(\.filename).joined(separator: ", "), systemImage: "paperclip")
                    .font(.orbitAsk(11.5, iOS: .caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }

            let displayPrompt = turn.displayPrompt
            if !displayPrompt.isEmpty || !turn.quotes.isEmpty {
                OrbitAskUserBubbleWidthLayout {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(turn.quotes) { quote in OrbitAskQuoteCard(quote: quote) { quoting?.go(to: quote) } }
                        if !displayPrompt.isEmpty {
                            OrbitAskFoldLayout(
                                foldedHeight: Self.foldedHeight, threshold: Self.foldedHeight * 2,
                                isOpen: isOpen, spacing: 6
                            ) {
                                OrbitAskText(
                                    parts: [prose.plain(displayPrompt)], shape: .hug,
                                    clipsToHeight: true, found: found
                                )
                                .environment(\.orbitAskSource, OrbitAskSource(.prompt, of: turn))
                                .environment(\.orbitAskTextActions, canEdit ? [edit] : [])
                                .clipped()
                                Button(isOpen ? "Show Less" : "Show More") {
                                    holdPlace()
                                    withAnimation(.smooth(duration: 0.22)) { places?.toggle("prompt", of: turn.id) }
                                }
                                .buttonStyle(.plain)
                                .font(.orbitAsk(12, weight: .medium, iOS: .caption))
                                .foregroundStyle(.secondary)
                            }
                            .clipped()
                        }
                    }
                    .padding(12)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contextMenu {
                        Group {
                            Button("Copy", systemImage: "doc.on.doc") {
                                OrbitAskMarkdownView.copyString(turn.promptMarkdown)
                            }
                            Button(edit.title, systemImage: edit.symbol, action: edit.perform).disabled(!canEdit)
                        }
                        .labelStyle(.titleAndIcon)
                    }
                    .onChange(of: quoting?.leads(to: OrbitAskSource(.prompt, of: turn)) == true, initial: true) {
                        if $1 { places?.setOpen("prompt", of: turn.id) }
                    }
                }
            }
        } actions: {
            // Touch copies a prompt from its menu.
            #if os(macOS)
                actionRow
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var prose: OrbitAskProse {
        OrbitAskProse(metrics: OrbitAskTextMetrics(size: fontSize), colorScheme: colorScheme)
    }

    #if os(macOS)
        private var actionRow: some View {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Text(verbatim: turn.startedAt.formatted(date: .omitted, time: .shortened))
                    .font(.orbitAsk(11.5, iOS: .caption))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                OrbitAskEditButton(action: edit).disabled(!canEdit)
                OrbitCopyButton(text: turn.promptMarkdown) { isCopied = $0 }
            }
        }
    #endif

    @ViewBuilder
    private func contextPill(_ page: BrowserAskPageContext) -> some View {
        let sources = page.excerpts
        if sources.isEmpty {
            if let quote = page.selection {
                sourceDisclosure(page.displayTitle, quote, page.address)
            } else if !page.displayTitle.isEmpty {
                pill(page.displayTitle)
            }
            ForEach(page.tabs) { pill($0.title) }
        } else {
            let extra = page.selection != nil && !sources.contains(where: { $0.id == page.tabID })
            let count = sources.count + (extra ? 1 : 0)
            DisclosureGroup(count == 1 ? "1 source" : "\(count) sources") {
                if let quote = page.selection {
                    sourceDisclosure(String(localized: "Selection"), quote, page.address)
                }
                ForEach(sources) { source in
                    sourceDisclosure(source.title, source.excerpt, source.address)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func pill(_ title: String, symbol: String = "globe") -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.orbitAsk(10, iOS: .caption2))
            Text(verbatim: title)
                .font(.orbitAsk(11.5, iOS: .caption))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
        .frame(maxWidth: isCompact ? 260 : 380, alignment: .trailing)
    }

    private func sourceDisclosure(_ title: String, _ text: String, _ address: String?) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let address, !address.isEmpty {
                    Text(verbatim: address)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(title.isEmpty ? String(localized: "Selected passage") : title, systemImage: "text.quote")
                .lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

#if os(macOS)
    /// Puts a prompt back in the message field, beside the button that copies it.
    private struct OrbitAskEditButton: View {
        let action: OrbitAskTextAction

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            Button(action: action.perform) {
                Image(systemName: action.symbol)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isHovering && isEnabled ? .primary : .secondary)
                    .opacity(isEnabled ? 1 : 0.4)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 18)
                    .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
            }
            .buttonStyle(.plain)
            .help(action.title)
            .accessibilityLabel(action.title)
            .onHover { isHovering = $0 }
        }
    }
#endif

// MARK: - Starters

/// A few quiet ways to begin, above the message field of a chat nothing was said in yet. They go as soon as the person
/// writes or attaches anything.
struct OrbitAskStarters: View {
    // MARK: - Variables

    let ask: AskSessionStore
    /// The chat being written, or the Space of a new one.
    let composerID: UUID?
    let spaceID: UUID?
    /// Whether a web page goes with the prompt. Asked here, as below, so that no view around this one follows it.
    let hasPage: () -> Bool
    /// Whether there are tabs to compare.
    let hasTabs: () -> Bool
    let onWrite: (String) -> Void
    let onOpenChat: (BrowserAskThread) -> Void

    // MARK: - Body

    var body: some View {
        // A whole page is what the first of them is about.
        if (ask.composers[composerID] ?? .init()).isUntouched {
            VStack(alignment: .leading, spacing: 0) {
                if hasPage() { starter(String(localized: "Summarize this page")) }
                if hasTabs() { starter(String(localized: "Compare my open tabs")) }
                if let chat = spaceID.flatMap(ask.chats)?.first(where: { $0.id != composerID }) {
                    Button("Continue “\(chat.title)”") { onOpenChat(chat) }
                }
            }
            .buttonStyle(OrbitAskStarterStyle())
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions - Subviews

    private func starter(_ prompt: String) -> some View {
        Button(prompt) { onWrite(prompt) }
    }
}

/// Plain words that darken under the pointer.
private struct OrbitAskStarterStyle: ButtonStyle {
    private struct Row: View {
        let configuration: Configuration

        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.orbitAsk(13, iOS: .footnote))
                .foregroundStyle(isHovered || configuration.isPressed ? .primary : Color.primary.opacity(0.72))
                .lineLimit(1)
                .truncationMode(.tail)
                #if os(iOS)
                    .frame(minHeight: 44)
                #else
                    .frame(minHeight: 32)
                #endif
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.14), value: isHovered)
        }
    }

    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }
}

// MARK: - Reply

/// The reply as far as it shows yet, with any trailing `[scratchpad]` marker removed. Only this is made again as its
/// words come in.
private struct OrbitAskReplyView: View {
    let turn: BrowserAskTurn
    let fontSize: CGFloat

    @Environment(\.orbitAskPace) private var pace

    var body: some View {
        let isRunning = turn.state.isRunning
        let reply = OrbitAskMarkdown.strippingScratchpad(
            from: pace?.reply(of: turn) ?? turn.reply, isStreaming: isRunning
        ).text
        OrbitAskMarkdownView(
            text: isRunning ? OrbitAskMarkdown.withWholeLinks(reply) : reply, fontSize: fontSize, page: turn.citedPage,
            cachesPrefix: isRunning)
    }
}

// MARK: - Hover Actions

/// What can be done with a message below it, which shows on the Mac while the pointer is over either. A chat scrolls its
/// messages under the pointer one after another, and only this view is made again as it does.
private struct OrbitAskHoverActions<Content: View, Actions: View>: View {
    // MARK: - Variables

    let alignment: HorizontalAlignment
    let spacing: CGFloat
    /// How tall they are, which is their place before they are first made.
    let height: CGFloat
    /// Whether they stay without the pointer, as while one says it is done.
    let isKept: Bool
    @ViewBuilder let content: Content
    /// Made only once the pointer has been there, since every message has some.
    @ViewBuilder let actions: () -> Actions

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var isHovered = false
    @State private var wasHovered = false

    // MARK: - Body

    var body: some View {
        VStack(alignment: alignment, spacing: spacing) {
            content
            #if os(macOS)
                // Most messages are only read, and never need them.
                Group { if wasHovered || voiceOver { actions() } else { Color.clear } }
                    .frame(height: height)
                    .opacity(isHovered || isKept ? 1 : 0.001)
                    .animation(.easeOut(duration: 0.14), value: isHovered || isKept)
            #else
                actions()
            #endif
        }
        .contentShape(Rectangle())
        #if os(macOS)
            .onHover {
                isHovered = $0
                wasHovered = wasHovered || $0
            }
        #endif
    }
}

// MARK: - Failure Remedies

extension OrbitAskTurnView {
    /// The one button that fits: signing in happens on the Mac that runs the agent, and another model only helps
    /// where there is one.
    @ViewBuilder
    private func remedyButton(for failure: AskFailure) -> some View {
        let providers = ask.providers(for: thread.hostDeviceID).filter(\.isReady)
        if failure.remedy == .signIn, !isRemoteHost, let onOpenSettings {
            Button("Sign In", action: onOpenSettings)
                .buttonStyle(.bordered)
                .controlSize(.small)
        } else if failure.remedy == .chooseAnotherModel, isLast, !providers.isEmpty {
            Menu("Choose Another Model") {
                ForEach(providers) { provider in
                    let models = ForEach(provider.models) { model in
                        Button {
                            ask.setModel(
                                providerID: provider.id, modelID: model.id,
                                effortID: ask.effort(for: model, of: provider.id, on: thread.hostDeviceID),
                                for: thread.id)
                            retry()
                        } label: {
                            Label {
                                Text(verbatim: model.title)
                            } icon: {
                                OrbitProviderIcon.menuImage(providerID: provider.id, fallbackSymbol: provider.symbol)
                            }
                        }
                    }
                    if provider.models.count > 8 {
                        Menu(provider.title, systemImage: provider.symbol) { models.labelStyle(.titleAndIcon) }
                    } else {
                        Section(provider.title) { models }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
        } else if isLast {
            againButton("Try Again", action: retry)
        }
    }

    private func againButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        let blocker = ask.sendBlocker(in: thread)
        return Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(blocker != nil)
            .help(blocker ?? "")
    }

    /// Asks the paired Mac to let this device run its Ask, or gives the command that does it there.
    @ViewBuilder
    private func remoteAccessRequest(of hostID: UUID) -> some View {
        let isRequesting = ask.requestingAccessHostIDs.contains(hostID)
        if let accessRequestNote, !accessRequestNote.isEmpty {
            Text(verbatim: accessRequestNote)
                .font(.orbitAsk(11.5, iOS: .caption))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        HStack(spacing: 8) {
            Button {
                accessRequestNote = nil
                Task {
                    let outcome = await ask.requestRemoteAskAccess(for: hostID)
                    accessRequestNote = outcome.message
                    if outcome.approved, outcome.message == nil, isLast { retry() }
                }
            } label: {
                if isRequesting {
                    HStack(spacing: 5) {
                        OrbitQuietProgressRing(size: 11)
                        Text("Waiting for \(ask.hosts.first { $0.id == hostID }?.name ?? "host Mac")…")
                    }
                } else {
                    Text("Request Access")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isRequesting)
            Button {
                OrbitAskMarkdownView.copyString(ask.hostAccessGrantCommand)
                isHostCommandCopied = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    isHostCommandCopied = false
                }
            } label: {
                Label(
                    isHostCommandCopied ? "Copied Command" : "Copy Host Command",
                    systemImage: isHostCommandCopied ? "checkmark" : "terminal"
                )
            }
            .buttonStyle(.bordered)
            .help(ask.hostAccessGrantCommand)
        }
        .controlSize(.small)
    }
}

// MARK: - Action Receipt Row

/// Compact one-line receipt for resolved approvals or workspace bindings.
struct OrbitAskReceiptRow: View {
    // MARK: - Variables

    let receipt: BrowserAskActionReceipt
    var onRevealPath: ((String) -> Void)? = nil

    private var symbol: String {
        switch receipt.outcome {
        case .allowed: "checkmark"
        case .skipped: "minus"
        case .createdWorkspace: "folder.badge.plus"
        case .boundWorkspace: "folder"
        }
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.orbitAsk(9.5, weight: .medium, iOS: .caption2))
                .foregroundStyle(.tertiary)
            Text(verbatim: receipt.summary)
                .font(.orbitAsk(11.5, iOS: .caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail = receipt.detail, !detail.isEmpty {
                Text(verbatim: "· \(detail)")
                    .font(.orbitAsk(11, iOS: .caption2))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if let onRevealPath, let folderPath = receipt.folderPath {
                Button("Show in Finder") {
                    onRevealPath(folderPath)
                }
                .buttonStyle(.plain)
                .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

extension BrowserAskThread {
    /// Compares only the lightweight chat-header fields read by `OrbitAskTurnView`, avoiding struct or `turns` copies.
    nonisolated func hasSameTurnHeader(as other: Self) -> Bool {
        id == other.id && title == other.title && workspacePath == other.workspacePath
            && hostDeviceID == other.hostDeviceID && remoteSessionID == other.remoteSessionID
            && spaceID == other.spaceID && providerID == other.providerID && isArchived == other.isArchived
            && leaseHeldByUser == other.leaseHeldByUser
    }

    /// Compares all non-`turns` fields in place without copying the thread or touching its turns.
    nonisolated func hasSameHeader(as other: Self) -> Bool {
        id == other.id && title == other.title && hostDeviceID == other.hostDeviceID
            && remoteSessionID == other.remoteSessionID && remoteVersion == other.remoteVersion
            && takesUnlocking == other.takesUnlocking && isFolderAgents == other.isFolderAgents
            && workspacePath == other.workspacePath && providerID == other.providerID
            && modelID == other.modelID && effortID == other.effortID && updatedAt == other.updatedAt
            && boundTabID == other.boundTabID && spaceID == other.spaceID && isArchived == other.isArchived
            && isPinned == other.isPinned && settledAt == other.settledAt && hasUnread == other.hasUnread
            && leaseHeldByUser == other.leaseHeldByUser && awaitsTitle == other.awaitsTitle
            && omitsPage == other.omitsPage && takenOut == other.takenOut && queue == other.queue
            && isQueuePaused == other.isQueuePaused && parentThreadID == other.parentThreadID
            && delegatedTaskID == other.delegatedTaskID && delegatedRole == other.delegatedRole
            && delegatedDepth == other.delegatedDepth && delegatedWorktreePath == other.delegatedWorktreePath
            && delegatedBranch == other.delegatedBranch && delegatedTrustCeiling == other.delegatedTrustCeiling
            && forkedFromThreadID == other.forkedFromThreadID && forkedFromTitle == other.forkedFromTitle
            && isCold == other.isCold
    }
}

extension Array where Element == BrowserAskTurn {
    /// O(1) when both arrays share a copy-on-write buffer; otherwise scans from the tail so active streaming diffs
    /// fail on the last turn without walking untouched history.
    nonisolated func isSameTurns(as other: Self) -> Bool {
        guard count == other.count else { return false }
        if isEmpty { return true }
        let sameBuffer = withUnsafeBufferPointer { lhs in
            other.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress }
        }
        if sameBuffer { return true }
        for index in stride(from: count - 1, through: 0, by: -1) {
            if self[index] != other[index] { return false }
        }
        return true
    }
}
