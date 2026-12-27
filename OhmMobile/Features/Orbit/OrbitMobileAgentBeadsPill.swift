import OhmCore
import SwiftUI

/// Borderless-safe mobile agent beads living inside iPad Topbar / Sidebar footer and iPhone bottom capsule.
/// Renders zero pixels when idle (`running + blocked == 0`).
struct OrbitMobileAgentBeadsPill: View {
    let model: MobileBrowserRootModel

    // Every view that reads an object from the environment is made again with
    // what is around it, so the bar that moves has this one instead.
    var body: some View { OrbitMobileAgentBeads(model: model) }

    @MainActor
    static func hasLiveThreads(ohm: OhmIntelligenceHost?, isBlocked: Bool) -> Bool {
        OrbitMobileAgentBeads.hasLiveThreads(ohm: ohm, isBlocked: isBlocked)
    }
}

private struct OrbitMobileAgentBeads: View {
    let model: MobileBrowserRootModel

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.dismiss) private var dismiss

    private var isBlocked: Bool {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked
    }

    var body: some View {
        let threads = Self.liveThreads(ohm: ohm, isBlocked: isBlocked)
        if !isBlocked, !threads.isEmpty {
            Button {
                model.send(.present(.agents))
            } label: {
                HStack(spacing: 4) {
                    ForEach(Array(threads.prefix(4))) { thread in
                        if Self.needsInput(thread, in: ohm?.intelligence?.ask) {
                            ZStack {
                                Circle()
                                    .fill(OhmStatusTone.danger.color)
                                    .frame(width: 10, height: 10)
                                Image(systemName: "exclamationmark")
                                    .font(.system(size: 6.5, weight: .heavy))
                                    .foregroundStyle(.white)
                            }
                        } else {
                            Circle()
                                .fill(OhmStatusTone.warning.color)
                                .frame(width: 7, height: 7)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(.fill.tertiary, in: Capsule())
                .contentShape(Capsule().inset(by: -9))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                threads.count == 1
                    ? Text("1 active agent")
                    : Text("\(threads.count) active agents")
            )
        }
    }

    @MainActor
    static func hasLiveThreads(
        ohm: OhmIntelligenceHost?,
        isBlocked: Bool
    ) -> Bool {
        guard !isBlocked, let ask = ohm?.intelligence?.ask else { return false }
        let parents = activeParentThreadIDs(in: ask)
        return ask.visibleThreads.contains { isLiveThread($0, parents: parents, in: ask) }
    }

    @MainActor
    fileprivate static func liveThreads(
        ohm: OhmIntelligenceHost?,
        isBlocked: Bool
    ) -> [BrowserAskThread] {
        guard !isBlocked, let ask = ohm?.intelligence?.ask else { return [] }
        // Asked again with every streamed word, so only chats with something under way are looked at closely.
        let parents = activeParentThreadIDs(in: ask)
        return ask.visibleThreads
            .filter { isLiveThread($0, parents: parents, in: ask) }
            .sorted { lhs, rhs in
                let lp = needsInput(lhs, in: ask) ? 1 : 0
                let rp = needsInput(rhs, in: ask) ? 1 : 0
                if lp != rp { return lp > rp }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    private static func activeParentThreadIDs(in ask: AskSessionStore) -> Set<UUID> {
        Set(ask.threads.filter { $0.isRunning || $0.lifecycleState == .needsInput }.compactMap(\.parentThreadID))
    }

    private static func isLiveThread(
        _ thread: BrowserAskThread,
        parents: Set<UUID>,
        in ask: AskSessionStore
    ) -> Bool {
        guard !thread.isDelegatedChild else { return false }
        return thread.isRunning || thread.lifecycleState == .needsInput || parents.contains(thread.id)
            || thread.remoteHasChildPendingApproval || thread.remoteIsWaitingForBackgroundWork
            || !ask.awaitedBackgroundTasks(for: thread.id).isEmpty
    }

    private static func needsInput(_ thread: BrowserAskThread, in ask: AskSessionStore?) -> Bool {
        thread.lifecycleState == .needsInput || ask?.hasChildPendingApproval(for: thread.id) == true
    }
}

/// Shell-hosted sheet listing active agent threads and inline approvals.
/// Supports medium and large detents so the keyboard never dismisses it mid-typing on iPhone.
struct OrbitMobileAgentsSheet: View {
    let model: MobileBrowserRootModel

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.dismiss) private var dismiss

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }

    private var isBlocked: Bool {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked
    }

    private var liveThreads: [BrowserAskThread] {
        OrbitMobileAgentBeads.liveThreads(
            ohm: ohm, isBlocked: isBlocked)
    }

    var body: some View {
        NavigationStack {
            Group {
                let threads = liveThreads
                if threads.isEmpty {
                    ContentUnavailableView("All Done", systemImage: "checkmark.circle")
                } else {
                    List {
                        if let ask {
                            ForEach(threads.filter(model.offers)) { thread in
                                OrbitMobileAgentRow(
                                    threadID: thread.id, ask: ask, canAnswer: { !isBlocked },
                                    open: { chat in
                                        model.openChat(chat)
                                        model.openAskTab()
                                    })
                            }
                        }
                        elsewhere(threads)
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Agents")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Open Agents", action: model.openAskTab)
                        .disabled(isBlocked)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    /// Where else agents are at work. Another Space's chats are named only in
    /// that Space.
    @ViewBuilder
    private func elsewhere(_ threads: [BrowserAskThread]) -> some View {
        let counts = Dictionary(grouping: threads.filter { !model.offers($0) }, by: \.spaceID).mapValues(\.count)
        let spaces = model.browser.spaceModels.filter { counts[$0.id] != nil }
        if !spaces.isEmpty {
            Section("Other Spaces") {
                ForEach(spaces) { space in
                    Button {
                        model.send(.close)
                        model.selectSpace(space.id)
                        model.send(.present(.agents))
                    } label: {
                        LabeledContent {
                            Text(counts[space.id] ?? 0, format: .number)
                        } label: {
                            Label(
                                space.settings.name,
                                systemImage: OrbitSpacePicker.symbolName(for: space, isLocked: false))
                        }
                    }
                    .tint(.primary)
                }
            }
        }
    }
}

/// A chat at work on two lines, with any approval it waits for and its agents on a line each.
private struct OrbitMobileAgentRow: View {
    // MARK: - Variables

    let threadID: UUID
    let ask: AskSessionStore
    let canAnswer: () -> Bool
    let open: (BrowserAskThread) -> Void

    // MARK: - Body

    var body: some View {
        if let thread = ask.thread(threadID) {
            let agents = ask.subagents(of: threadID).filter(\.isActive)
            VStack(alignment: .leading, spacing: 8) {
                chat(thread, agentCount: agents.count)
                card(for: thread)
                if !agents.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(agents) { agent($0) }
                    }
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 40 }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if thread.isRunning {
                    Button("Stop", systemImage: "stop.fill") { ask.stop(thread.id) }.tint(OhmStatusTone.danger.color)
                } else if ask.canCancelPendingWork(in: thread) {
                    Button("Cancel", systemImage: "stop.fill") { ask.cancelAllPendingWork(in: thread.id) }.tint(
                        OhmStatusTone.danger.color)
                }
            }
        }
    }

    // MARK: - Actions - Rows

    private func chat(_ thread: BrowserAskThread, agentCount: Int) -> some View {
        Button {
            open(thread)
        } label: {
            HStack(spacing: 12) {
                OrbitProviderIcon(providerID: thread.providerID ?? thread.turns.last?.providerID, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: title(of: thread))
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        OrbitAgentTimer(
                            turn: thread.turns.last,
                            since: thread.isRunning ? nil : ask.waitingSince(for: thread.id)
                        )
                        .font(.footnote)
                    }
                    OrbitAgentActivity(
                        thread: thread, state: ask.effectiveLifecycleState(of: thread), agentCount: agentCount,
                        job: ask.awaitedBackgroundTasks(for: thread.id).first?.title, place: place(of: thread)
                    )
                    .font(.subheadline)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// One agent at work for the chat above it, on a single line.
    @ViewBuilder
    private func agent(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let child = ask.namedChat(item.childThreadID)
        Button {
            if let child { open(child) }
        } label: {
            HStack(spacing: 8) {
                OrbitProviderIcon(providerID: item.providerID, fallbackSymbol: "person.2", size: 16)
                HStack(spacing: 0) {
                    Text(verbatim: OrbitAgentInsight.title(item.title)).foregroundStyle(.primary)
                    Text(verbatim: " · \(summary(of: item, child: child))").foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                OrbitAgentTimer(since: item.startedAt)
            }
            .font(.footnote)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(child == nil)
        .contextMenu {
            if child != nil || ask.thread(threadID)?.hostDeviceID == nil {
                Button("Stop Subagent", systemImage: "stop.circle") {
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                }
                .labelStyle(.titleAndIcon)
            }
        }
        .padding(.leading, 40)
        if let child { card(for: child) }
    }

    @ViewBuilder
    private func card(for thread: BrowserAskThread) -> some View {
        if let approval = thread.pendingApproval {
            OrbitApprovalCard(
                approval: OrbitAgentInsight.droppingRepeats(in: approval), thread: thread, ask: ask,
                canAnswer: canAnswer
            )
            .id(approval.id)
            .controlSize(.small)
        }
    }

    // MARK: - Actions

    private func title(of thread: BrowserAskThread) -> String {
        let title = OrbitAgentInsight.title(thread.title)
        return title.isEmpty ? String(localized: "New Chat") : title
    }

    private func summary(of item: AskSessionStore.AskSubagentItem, child: BrowserAskThread?) -> String {
        if item.needsApproval { return String(localized: "Needs approval") }
        guard let child else { return OrbitAgentInsight.plain(item.summary) ?? item.state.title }
        return OrbitAgentInsight(of: child, state: ask.effectiveLifecycleState(of: child)).text
    }

    /// The folder a chat works in and the Mac it runs on, where that is another one.
    private func place(of thread: BrowserAskThread) -> String? {
        let folder = thread.workspacePath.map { ask.name(of: AskFolder(hostID: thread.hostDeviceID, path: $0)) }
        let host = thread.hostDeviceID == nil ? nil : ask.host(of: thread).flatMap { $0.isLocal ? nil : $0.name }
        let names = [folder, host].compactMap(\.self)
        return names.isEmpty ? nil : names.joined(separator: " · ")
    }
}

// MARK: - Live Insight

/// What a chat is doing this moment, as one short line.
private struct OrbitAgentInsight {
    // MARK: - Static Variables

    /// How much of the end of a long thought or reply is read, so each new word stays cheap.
    private static let tailLength = 2400
    private static let commandLength = 36
    private static let shellKeywords: Set = ["for", "while", "until", "if", "case", "function", "{", "[", "[["]

    // MARK: - Variables

    var text: String
    /// The tool at work. A chat without one shows the mark of its state.
    var symbol: String?
    /// How many steps it is into its work, while it is on one.
    var step: Int?
    /// Whether the line names an action, which leaves room for where it happens, rather than the chat's own words.
    var isAction = false

    // MARK: - Initializers

    init(of thread: BrowserAskThread, state: BrowserAskLifecycleState, agentCount: Int = 0, job: String? = nil) {
        text = Self.shorteningAddresses(in: thread.shortLiveSummary)
        if let approval = thread.pendingApproval {
            text = Self.request(approval)
        } else if state == .needsInput {
            if !thread.hasPendingSecretPrompt { text = String(localized: "Subagent needs approval") }
        } else if state == .waiting {
            wait(on: agentCount, job: job)
        } else if let turn = thread.turns.last, state != .unreachable {
            if turn.state == .done {
                text = Self.plain(turn.reply) ?? OrbitAskWorkSummary.describe(steps: turn.steps)?.text ?? state.title
            } else if turn.state.isRunning, !thread.leaseHeldByUser {
                follow(turn, agentCount: agentCount)
            }
        }
    }

    // MARK: - Actions - Work

    private mutating func follow(_ turn: BrowserAskTurn, agentCount: Int) {
        let steps = turn.steps.filter { $0.delegated == nil }
        if let current = steps.last(where: \.isActive) {
            let category = OrbitAskWorkSummary.category(for: current.toolName, kind: current.kind)
            if category == .agent, agentCount > 0 { return wait(on: agentCount, job: nil) }
            describe(current, category: category)
            step = steps.count > 1 ? steps.count : nil
        } else if let words = Self.passage(in: turn.reply)
            ?? Self.thought(in: turn.reasoning.dropFirst(steps.last?.reasoningOffset ?? 0))
        {
            text = words
        } else if agentCount > 0 {
            wait(on: agentCount, job: nil)
        } else {
            text = turn.modelTitle.map { String(localized: "Thinking · \($0)") } ?? String(localized: "Starting")
            isAction = true
        }
    }

    private mutating func wait(on agentCount: Int, job: String?) {
        isAction = true
        if agentCount > 0 {
            symbol = "arrow.triangle.branch"
            text =
                agentCount == 1
                ? String(localized: "Waiting on 1 subagent") : String(localized: "Waiting on \(agentCount) subagents")
        } else if let job {
            symbol = "terminal"
            let name = job.contains(/\s-|[|&;<>\/]/) ? Self.command(job) ?? job : job
            text = String(localized: "Waiting on \(name)")
        } else {
            text = String(localized: "Waiting")
        }
    }

    private mutating func describe(_ step: BrowserAskStep, category: OrbitAskWorkSummary.Category) {
        isAction = true
        symbol =
            category == .read ? "doc.text" : OrbitAskWorkSummary.symbol(for: step.toolName, kind: step.kind)
        if let intent = OrbitAskWorkSummary.intent(of: step) {
            text = Self.shorteningAddresses(in: intent)
            return
        }
        let label = OrbitAskWorkSummary.activeActionLabel(for: step.toolName, kind: step.kind)
        let detail = OrbitAskWorkSummary.scrubbedDetail(for: step)?.split(whereSeparator: \.isNewline).first
            .map(String.init)
        text = label
        switch category {
        case .command:
            text = detail.flatMap(Self.command).map { "\(label) \($0)" } ?? String(localized: "Running a script")
        case .read, .edit:
            if let detail { text = "\(label) \((detail as NSString).lastPathComponent)" }
        case .site:
            let address = step.page?.address ?? detail
            if let host = address.flatMap({ URL(string: $0)?.host() }) {
                text = String(localized: "Browsing \(host.replacing(/^www\./, with: ""))")
            }
        case .search:
            if let detail { text = String(localized: "\(label) for \(detail)") }
        default: break
        }
    }

    /// What an approval is for, leaving out what the card under it says itself.
    private static func request(_ approval: BrowserAskApproval) -> String {
        if approval.asksToSignIn { return String(localized: "Waiting for you to sign in") }
        // A command names its folder in place of its tool.
        let isCommand =
            ["~", "/"].contains(approval.toolName.first)
            || OrbitAskWorkSummary.category(for: approval.toolName) == .command
        guard approval.kind == .action, isCommand,
            let action = approval.detail?.split(whereSeparator: \.isNewline).first.flatMap({ command(String($0)) }),
            !approval.summary.localizedCaseInsensitiveContains(action)
        else { return String(localized: "Needs approval") }
        return String(localized: "Needs approval · \(action)")
    }

    /// `approval` without details that only say again what its card shows.
    static func droppingRepeats(in approval: BrowserAskApproval) -> BrowserAskApproval {
        var shown = approval
        let lines = approval.detail?.split(whereSeparator: \.isNewline) ?? []
        if lines.allSatisfy({ approval.summary.contains($0) || approval.toolName == $0 }) { shown.detail = nil }
        return shown
    }

    // MARK: - Actions - Words

    /// The program `line` runs and what it is told to do, such as "git status", without its flags, paths and pipes.
    private static func command(_ line: String) -> String? {
        let inner = line.replacing(/^\S*sh\s+(?:-\w+\s+)*-\w*c\s+/, with: "").trimmingCharacters(
            in: .init(charactersIn: " '\""))
        let words = shorteningAddresses(in: AgentStepWork(command: inner).headline ?? inner)
            .replacing(/^(?:(?:sudo|time|nohup|exec|command)\s+)+/, with: "")
            .replacing(/^git\s+-C\s+(?:"[^"]*"|'[^']*'|\S+)/, with: "git")
            .prefix { !"|&;<>()".contains($0) }
            .split(whereSeparator: \.isWhitespace)
        guard let program = words.first, !shellKeywords.contains(String(program)) else { return nil }
        let arguments = words.dropFirst().prefix { $0.wholeMatch(of: /[\w.@~\/][\w.@~:\/+-]*/) != nil }
        let isRunner = arguments.first == "run" || arguments.first == "exec"
        let name = ([program] + arguments.prefix(isRunner ? 2 : 1))
            .map { (String($0) as NSString).lastPathComponent }.joined(separator: " ")
        return name.count > commandLength ? name.prefix(commandLength - 1) + "…" : name
    }

    /// The title of the latest thought, or else what it says.
    private static func thought(in reasoning: Substring) -> String? {
        let heading = OrbitAskWorkSummary.thoughtBlocks(from: String(reasoning.suffix(tailLength))).suffix(3)
            .last { $0.hasPrefix("**") }
        return heading.flatMap { plain(OrbitAskWorkSummary.thoughtLine(from: $0)) } ?? passage(in: String(reasoning))
    }

    /// The paragraph, heading or list item being written, leaving out code and tables.
    private static func passage(in markdown: String) -> String? {
        let tail = markdown.suffix(tailLength)
        let isInCode = markdown[..<tail.startIndex].components(separatedBy: "```").count.isMultiple(of: 2)
        let passages = BrowserAskMathParser.blocks(in: (isInCode ? "```\n" : "") + tail).compactMap { block in
            switch block {
            case .heading(_, let text), .paragraph(let text): text
            case .list(let items): items.last?.text
            default: nil
            }
        }
        // One that has only begun says less than the one before it.
        return (passages.last { $0.count >= 16 } ?? passages.last).flatMap(plain)
    }

    /// `markdown` without its marks, including those still being written, and with addresses cut to their site.
    static func plain(_ markdown: String) -> String? {
        let text = BrowserAskTurn(id: UUID(), prompt: "", reply: markdown).plainReply
            .replacing(/\[([^\]]*)\]\([^)]*$/) { $0.1 }
            .replacing(/^(?:[#>*+\-]+(?:\s+|$))+/, with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        let line = shorteningAddresses(in: text).trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : String(line.prefix(160))
    }

    /// `title` on one line, where one that is only an address keeps its path.
    static func title(_ title: String) -> String {
        let line = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let address = line.wholeMatch(of: /https?:\/\/(?:www\.)?([^\s?#]+?)\/?(?:[?#]\S*)?/) {
            return String(address.1)
        }
        return shorteningAddresses(in: line)
    }

    private static func shorteningAddresses(in text: String) -> String {
        text.replacing(/https?:\/\/(?:www\.)?([^\s\/?#)]+)[^\s)]*/) { $0.1 }
    }
}

/// The live line of a chat. It holds only values, so words streaming into one chat never draw another's again.
private struct OrbitAgentActivity: View {
    // MARK: - Variables

    let thread: BrowserAskThread
    let state: BrowserAskLifecycleState
    let agentCount: Int
    let job: String?
    /// The folder or Mac it works on, named where the line has room to spare.
    let place: String?

    // MARK: - Body

    var body: some View {
        let insight = OrbitAgentInsight(of: thread, state: state, agentCount: agentCount, job: job)
        let detail = insight.isAction ? place ?? insight.step.map { String(localized: "Step \($0)") } : nil
        HStack(spacing: 5) {
            if let symbol = insight.symbol {
                Image(systemName: symbol).imageScale(.small).frame(width: 14).accessibilityHidden(true)
            } else if state != .unreadDone {
                OrbitAskStatusMark(state: state).imageScale(.small).frame(width: 14).accessibilityHidden(true)
            }
            ViewThatFits(in: .horizontal) {
                if let detail {
                    HStack(spacing: 0) {
                        Text(verbatim: insight.text)
                        Text(verbatim: " · \(detail)")
                    }
                }
                Text(verbatim: insight.text)
            }
            .truncationMode(.tail)
        }
        .lineLimit(1)
        .foregroundStyle(.secondary)
    }
}

/// How long a chat has worked or waited, or worked in the end.
private struct OrbitAgentTimer: View {
    // MARK: - Variables

    var turn: BrowserAskTurn?
    /// When it began to wait, or an agent began to work.
    var since: Date?

    // MARK: - Body

    var body: some View {
        Group {
            if let since {
                TimelineView(.periodic(from: .now, by: 1)) { label($0.date.timeIntervalSince(since)) }
            } else if let turn, turn.state.isRunning {
                TimelineView(.periodic(from: .now, by: 1)) { label(turn.worked(until: $0.date)) }
            } else if let turn, let end = turn.finishedAt {
                label(turn.worked(until: end))
            }
        }
        .monospacedDigit()
        .foregroundStyle(.tertiary)
        .fixedSize()
    }

    // MARK: - Actions

    private func label(_ duration: TimeInterval) -> Text {
        Text(
            Duration.seconds(max(1, duration.rounded())),
            format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }
}
