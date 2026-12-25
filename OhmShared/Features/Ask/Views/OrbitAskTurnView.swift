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
    let onEditAndResend: (String) -> Void
    var onRevealPath: ((String) -> Void)?
    var onRevealMemoryPath: ((String) -> Void)?
    var onForgetMemory: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
    /// Opens a link in the reply, given the page the reply is about; false for
    /// one only the system opens, such as a mail address.
    var onOpenLink: ((URL, BrowserAskReadPage?) -> Bool)?

    /// Opens another chat, in its own Space.
    var onOpenChat: ((UUID) -> Void)?

    @Environment(\.orbitAskPace) private var pace
    @Environment(\.orbitAskFileOpener) private var fileOpener
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A running turn as it shows, which follows `latest` with one motion as steps come, end and fold.
    @State private var running: BrowserAskTurn?
    @State private var isActionCopied = false
    @State private var isHostCommandCopied = false
    @State private var accessRequestNote: String?

    private var turn: BrowserAskTurn { running?.id == latest.id ? running ?? latest : latest }
    private var isRemoteHost: Bool { thread.hostDeviceID != nil }
    private var isRemoteTurn: Bool { isRemoteHost || turn.remoteMessageID != nil }
    private var offloadedMacName: String? {
        guard turn.host?.isOffloaded == true, let deviceID = turn.host?.deviceID else { return nil }
        return ask.hostName(for: deviceID)
    }
    private var offloadedMacSymbol: String {
        guard let deviceID = turn.host?.deviceID else { return "desktopcomputer" }
        return ask.hosts.first { $0.id == deviceID }?.symbol ?? "desktopcomputer"
    }
    nonisolated private var isLast: Bool { latest.id == thread.turns.last?.id }

    private func isRemoteAccessPermissionError(_ message: String) -> Bool {
        guard isRemoteHost else { return false }
        return message.contains("Run Ask & Tabs")
            || message.contains("Tabs Only")
            || message.contains("Tabs & Read Ask")
            || (message.hasPrefix("Requires ") && message.contains(" access"))
    }

    private func retry() {
        ask.retry(turn.id, in: thread.id)
    }

    // MARK: - Actions - Comparing

    /// What the closures do goes by the chat and the turn, which are the same where these are.
    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.isLast == other.isLast && one.isCompact == other.isCompact && one.bodyFontSize == other.bodyFontSize
            && one.thread.hasSameTurnHeader(as: other.thread) && one.found == other.found && one.latest == other.latest
    }

    // MARK: - Body

    var body: some View {
        let hasReply = pace?.hasReply(turn) ?? !turn.reply.isEmpty
        // A reply that took no steps takes the place of its "Working" line, rather than losing it from above as it ends.
        let showsTimeline = turn.hasWorkLog || (turn.state.isRunning && !hasReply)
        VStack(alignment: .leading, spacing: 14) {
            if let wake = turn.wakeNotification {
                OrbitAskSystemWakeRow(wake: wake, startedAt: turn.startedAt)
            } else {
                OrbitAskPromptView(
                    turn: turn, isRemote: isRemoteTurn, found: found, isCompact: isCompact, fontSize: bodyFontSize
                ) {
                    ask.setQuotes(turn.quotes, for: thread.id)
                    onEditAndResend(turn.displayPrompt)
                }
            }

            if showsTimeline {
                OrbitAskWorkTimelineView(
                    turn: turn, hasReply: hasReply, bodyFontSize: bodyFontSize, actions: stepActions)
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

            if let offloadedMacName {
                HStack(spacing: 5) {
                    Image(systemName: offloadedMacSymbol)
                        .font(.system(size: 10))
                    Text("Running on \(offloadedMacName) (offloaded)")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
                .accessibilityElement(children: .combine)
            }

            statusAndFootnotes(showsTimeline: showsTimeline)

            // iOS renders this once in OrbitMobileAskConversation's transcript footer.
            #if os(macOS)
                if isLast, !turn.state.isRunning {
                    OrbitAskWaitingForBackgroundRow(thread: thread, ask: ask)
                }
            #endif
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
        .environment(\.orbitAskPace, pace?.isComing(turn) == true ? pace : nil)
        .onChange(of: latest, initial: true) {
            guard running != nil || latest.state.isRunning else { return }
            withAnimation(turn.shape == latest.shape || reduceMotion ? nil : OrbitAskWorkTimelineView.motion) {
                running = latest.state.isRunning ? latest : nil
            }
            pace?.follow(latest)
        }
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
        HStack(spacing: 8) {
            OrbitCopyButton(text: turn.reply) { isActionCopied = $0 }
            #if os(macOS)
                if !isRemoteTurn, !isCompact {
                    Button {
                        ask.branch(thread.id, after: turn.id)
                    } label: {
                        actionSymbol("arrow.triangle.branch")
                    }
                    .buttonStyle(.plain)
                    .help("New Chat from Here")
                    .accessibilityLabel("New Chat from Here")
                }
            #else
                ShareLink(item: turn.reply) { actionSymbol("square.and.arrow.up") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Share")
            #endif
            let speaker = OrbitAskSpeaker.shared
            Button {
                speaker.toggle(turn.id, reading: turn.reply)
            } label: {
                actionSymbol(speaker.turnID == turn.id ? "stop.fill" : "speaker.wave.2")
            }
            .buttonStyle(.plain)
            .help(speaker.turnID == turn.id ? "Stop Reading" : "Read Aloud")
            .accessibilityLabel(speaker.turnID == turn.id ? "Stop Reading" : "Read Aloud")
            let end = turn.finishedAt ?? turn.startedAt
            Text(verbatim: end.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .help(
                    [turn.modelTitle, end.formatted(date: .abbreviated, time: .standard)].compactMap(\.self)
                        .joined(separator: " · "))
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func actionSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .frame(minHeight: 22)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func statusAndFootnotes(showsTimeline: Bool) -> some View {
        switch turn.state {
        case .running:
            if turn.isReconnecting {
                HStack(spacing: 6) {
                    OrbitQuietProgressRing(size: 11)
                    Text("Reconnecting…")
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        case .done:
            EmptyView()
        case .failed(let message):
            let isRemoteAccessError = isRemoteAccessPermissionError(message)
            let failure = AskFailure(message)
            let agentName =
                ask.provider(turn.providerID ?? thread.providerID, for: thread.hostDeviceID)?.title
                ?? String(localized: "The agent")
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OhmStatusTone.danger.color)
                    Text(verbatim: isRemoteAccessError ? message : failure.sentence(naming: agentName))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .help(failure.details)
                        .contextMenu {
                            Button("Copy Details", systemImage: "doc.on.doc") {
                                OrbitAskMarkdownView.copyString(failure.details)
                            }
                        }
                }
                if isRemoteAccessError, let hostID = thread.hostDeviceID {
                    remoteAccessRequest(of: hostID)
                } else {
                    remedyButton(for: failure)
                }
            }
        case .stopped:
            if !showsTimeline || isLast {
                HStack(spacing: 8) {
                    if !showsTimeline {
                        Text(turn.endedByQuit ? "Interrupted when Ohm quit" : "You stopped")
                            .font(.system(size: 11.5))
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
        case .redirected:
            if !showsTimeline {
                Text(verbatim: turn.state.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }

        if !turn.memoryReceipts.isEmpty {
            OrbitAskMemoryRow(
                turn: turn,
                onRevealPath: isRemoteTurn ? nil : onRevealMemoryPath,
                onForgetMemory: onForgetMemory
            )
        }
    }
}

// MARK: - System Wake Row

/// Quiet horizontal divider rendered in place of a user bubble for automated wake turns.
private struct OrbitAskSystemWakeRow: View, Equatable {
    // MARK: - Variables

    let wake: AskWakeNotification
    let startedAt: Date

    private var symbol: String {
        switch wake.source {
        case .delegatedTask: "arrow.triangle.branch"
        case .backgroundTask: "terminal"
        case .monitor: "eye"
        case .scheduledTask: "clock"
        case .system: "arrow.triangle.2.circlepath"
        }
    }

    private var label: String {
        let trimmed = wake.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return switch wake.source {
        case .delegatedTask: String(localized: "Delegated task finished")
        case .backgroundTask: String(localized: "Background task finished")
        case .monitor: String(localized: "Monitor update")
        case .scheduledTask: String(localized: "Scheduled task")
        case .system: String(localized: "System update")
        }
    }

    // MARK: - Actions - Comparing

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.wake == other.wake && one.startedAt == other.startedAt
    }

    // MARK: - Body

    var body: some View {
        let timestamp = startedAt.formatted(date: .omitted, time: .shortened)
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.secondary.opacity(0.24))
                .frame(height: 1)
                .frame(minWidth: 16)
                .accessibilityHidden(true)
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.orbitAsk(10.5, weight: .medium, iOS: .caption2))
                Text(verbatim: label)
                    .font(.orbitAsk(11, iOS: .caption2))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
            .layoutPriority(1)
            .help("\(label) · \(timestamp)")
            Rectangle()
                .fill(Color.secondary.opacity(0.24))
                .frame(height: 1)
                .frame(minWidth: 16)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(label), \(timestamp)"))
    }
}

// MARK: - Waiting For Background Row

/// Calm footer indicator shown below the last turn while delegated or background work keeps the thread alive.
struct OrbitAskWaitingForBackgroundRow: View {
    // MARK: - Variables

    let thread: BrowserAskThread
    let ask: AskSessionStore

    private var pendingTitles: [String] {
        var titles: [String] = []
        for task in ask.pendingBackgroundTasksByThread[thread.id] ?? [] {
            let trimmed = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !titles.contains(trimmed) { titles.append(trimmed) }
        }
        for record in ask.orchestration.tasks.values
        where record.parentThreadID == thread.id && !record.didNotifyTerminal && !record.wasCancelled {
            let trimmed = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !titles.contains(trimmed) { titles.append(trimmed) }
        }
        return titles
    }

    private var label: String {
        let titles = pendingTitles
        guard let first = titles.first else {
            return String(localized: "Waiting for background work…")
        }
        let extra = titles.count - 1
        return extra > 0
            ? String(localized: "Waiting for \(first) +\(extra)")
            : String(localized: "Waiting for \(first)")
    }

    // MARK: - Actions

    private func cancelPendingWork() {
        let threadID = thread.id
        ask.disposePendingWakes(in: threadID)
        let active = ask.orchestration.tasks.values.filter {
            $0.parentThreadID == threadID && !$0.didNotifyTerminal && !$0.wasCancelled
        }
        for record in active {
            ask.orchestration.tasks[record.taskID]?.wasCancelled = true
            let waiters = ask.orchestration.tasks[record.taskID]?.waiters ?? []
            ask.orchestration.tasks[record.taskID]?.waiters.removeAll()
            for waiter in waiters { waiter.resume() }
            if ask.thread(record.childThreadID)?.isRunning == true {
                ask.stop(record.childThreadID)
            }
        }
        ask.pendingBackgroundTasksByThread[threadID] = nil
        ask.backgroundWorkRevision &+= 1
    }

    // MARK: - Body

    var body: some View {
        if !thread.isRunning, ask.delegatedWorkState(for: thread.id) == .waitingForBackground {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.orbitAsk(11.5, iOS: .caption))
                    Text(verbatim: label)
                        .font(.orbitAsk(12, iOS: .caption))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                Button(action: cancelPendingWork) {
                    Label("Cancel", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
    let onResend: @MainActor () -> Void

    @Environment(\.orbitAskHoldPlace) private var holdPlace
    @Environment(\.orbitAskQuoting) private var quoting
    @Environment(\.orbitAskPlaces) private var places
    @Environment(\.colorScheme) private var colorScheme
    @State private var isCopied = false
    @State private var height: CGFloat = 0

    private var isOpen: Bool { places?.isOpen("prompt", of: turn.id) == true }

    // MARK: - Actions - Comparing

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.turn.id == other.turn.id && one.turn.prompt == other.turn.prompt
            && one.turn.startedAt == other.turn.startedAt && one.turn.quotes == other.turn.quotes
            && one.turn.attachedPage == other.turn.attachedPage && one.turn.attachments == other.turn.attachments
            && one.turn.isSteered == other.turn.isSteered && one.isRemote == other.isRemote && one.found == other.found
            && one.isCompact == other.isCompact && one.fontSize == other.fontSize
    }

    private static func mayExceedFoldHeight(_ text: String, fontSize: CGFloat) -> Bool {
        if text.utf8.count >= 160 { return true }
        let maxLines = max(4, Int((Self.foldedHeight * 2) / (fontSize * 2.0)))
        var newlines = 0
        for byte in text.utf8 where byte == 0x0A {
            newlines += 1
            if newlines >= maxLines { return true }
        }
        return false
    }

    // MARK: - Body

    var body: some View {
        OrbitAskHoverActions(alignment: .trailing, spacing: 5, height: 18, isKept: isCopied) {
            if turn.isSteered {
                OrbitAskSteerEyebrow()
            }
            if let page = turn.attachedPage {
                contextPill(page)
            }
            // Where the files are, their pictures show as pictures (including drawings kept on this device).
            let pictures = turn.attachments.filter { $0.isImage && (!isRemote || !$0.path.isEmpty) }
            let files = turn.attachments.filter { !pictures.contains($0) }
            if !pictures.isEmpty {
                HStack(spacing: 6) {
                    ForEach(pictures) {
                        OrbitAskPictureView(name: $0.filename, source: $0.path, tallest: 96)
                            .environment(\.orbitAskHostFiles, nil)
                    }
                }
            }
            if !files.isEmpty {
                Label(files.map(\.filename).joined(separator: ", "), systemImage: "paperclip")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }

            OrbitAskUserBubbleWidthLayout {
                let displayPrompt = turn.displayPrompt
                let checksHeight = Self.mayExceedFoldHeight(displayPrompt, fontSize: fontSize)
                let isLong = checksHeight && height >= Self.foldedHeight * 2
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(turn.quotes) { quote in OrbitAskQuoteCard(quote: quote) { quoting?.go(to: quote) } }
                    if !displayPrompt.isEmpty {
                        let textView = OrbitAskText(parts: [prose.plain(displayPrompt)], shape: .hug, found: found)
                            .environment(\.orbitAskSource, OrbitAskSource(.prompt, of: turn))
                            .environment(\.orbitAskTextActions, [resend])
                        if checksHeight {
                            textView
                                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
                                .frame(height: isLong && !isOpen ? Self.foldedHeight : nil, alignment: .top)
                                .clipped()
                        } else {
                            textView
                        }
                    }
                    if isLong {
                        Button(isOpen ? "Show Less" : "Show More") {
                            holdPlace()
                            withAnimation(.smooth(duration: 0.22)) { places?.toggle("prompt", of: turn.id) }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(turn.promptMarkdown) }
                    Button(resend.title, systemImage: resend.symbol, action: resend.perform)
                }
                .onChange(of: quoting?.leads(to: OrbitAskSource(.prompt, of: turn)) == true, initial: true) {
                    if $1 { places?.setOpen("prompt", of: turn.id) }
                }
            }
        } actions: {
            actionRow
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var prose: OrbitAskProse {
        OrbitAskProse(metrics: OrbitAskTextMetrics(size: fontSize), colorScheme: colorScheme)
    }

    private var resend: OrbitAskTextAction {
        OrbitAskTextAction(
            title: String(localized: "Edit & Resend"), symbol: "arrow.uturn.backward", perform: onResend)
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Text(verbatim: turn.startedAt.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            OrbitCopyButton(text: turn.promptMarkdown) { isCopied = $0 }
        }
    }

    @ViewBuilder
    private func contextPill(_ page: BrowserAskPageContext) -> some View {
        let sources = page.excerpts
        if sources.isEmpty {
            if let quote = page.selection {
                sourceDisclosure(page.displayTitle, quote, page.address)
            } else if !page.displayTitle.isEmpty {
                pagePill(page.displayTitle)
            }
            ForEach(page.tabs) { pagePill($0.title) }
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

    private func pagePill(_ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "globe")
                .font(.system(size: 10))
            Text(verbatim: title)
                .font(.system(size: 11.5))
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
            text: isRunning ? OrbitAskMarkdown.withWholeLinks(reply) : reply, fontSize: fontSize, page: turn.citedPage)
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
    @ViewBuilder let actions: Actions

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var isHovered = false
    @State private var wasHovered = false

    // MARK: - Body

    var body: some View {
        VStack(alignment: alignment, spacing: spacing) {
            content
            #if os(macOS)
                // Most messages are only read, and never need them.
                Group { if wasHovered || voiceOver { actions } else { Color.clear } }
                    .frame(height: height)
                    .opacity(isHovered || isKept ? 1 : 0.001)
                    .animation(.easeOut(duration: 0.14), value: isHovered || isKept)
            #else
                actions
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
                                providerID: provider.id, modelID: model.id, effortID: model.defaultEffortID,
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
                .font(.system(size: 11.5))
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
            if let onRevealPath, let folderPath = receipt.folderPath {
                Button("Finder") {
                    onRevealPath(folderPath)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Memory Row

/// Quiet inline disclosure showing memory notes supplied to a turn, with optional
/// Forget and Show in Finder actions.
struct OrbitAskMemoryRow: View {
    // MARK: - Variables

    let turn: BrowserAskTurn
    var onRevealPath: ((String) -> Void)? = nil
    var onForgetMemory: ((String) -> Void)? = nil

    @State private var isExpanded = false

    // MARK: - Body

    var body: some View {
        DisclosureGroup("Saved to memory", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(turn.memoryReceipts) { receipt in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: receipt.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(
                            verbatim: receipt.scopeLabel.isEmpty
                                ? receipt.matchReason : "\(receipt.scopeLabel) · \(receipt.matchReason)"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                        if let excerpt = receipt.excerpt, !excerpt.isEmpty {
                            Text(verbatim: excerpt)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                                .textSelection(.enabled)

                            if onRevealPath != nil || (turn.remoteMessageID == nil && onForgetMemory != nil) {
                                HStack(spacing: 10) {
                                    if let onRevealPath, !receipt.filePath.isEmpty {
                                        Button("Show in Finder") {
                                            onRevealPath(receipt.filePath)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    }
                                    if turn.remoteMessageID == nil, onForgetMemory != nil {
                                        Button("Forget") {
                                            onForgetMemory?(receipt.id)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(OhmStatusTone.danger.color)
                                    }
                                }
                                .padding(.top, 2)
                            }
                        } else {
                            Text(receipt.excerpt == nil ? "Stored on your Mac" : "Forgotten")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    if receipt.id != turn.memoryReceipts.last?.id {
                        Divider()
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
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

extension BrowserAskTurn {
    /// What the turn is made of, which changes only as something comes, ends or folds.
    fileprivate var shape: [String] {
        steps.map { $0.id + ($0.isActive ? "…" : "") }
            + ["\(state.isRunning) \(reasoning.isEmpty) \(isReconnecting) \(pendingApprovals.count)"]
    }
}
