import AppKit
import Observation
import OhmCore
import SwiftUI

/// Shared state for Topbar/Sidebar `OrbitAgentBeadsButton` and its native popover.
/// Reads directly from `AskSessionStore`'s single thread lifecycle state machine
/// (`needsInput`, `working`, `failed`, `unreadDone`) with zero separate read/acknowledge state.
@Observable
@MainActor
final class OrbitAgentBeadsController {
    // MARK: - Variables

    var isPresented = false
    @ObservationIgnored var onOpenInDrawer: ((UUID) -> Void)?
    @ObservationIgnored var onOpenInTab: ((UUID) -> Void)?

    // MARK: - Actions - Status

    func statusThreads(in ask: AskSessionStore?, currentSpaceID: UUID?) -> [BrowserAskThread] {
        ask?.shellStatusThreads(in: currentSpaceID) ?? []
    }

    func statusSummaries(in ask: AskSessionStore?, currentSpaceID: UUID?) -> [AskShellThreadSummary] {
        ask?.shellStatusSummaries(in: currentSpaceID) ?? []
    }

    func close() {
        isPresented = false
    }

    /// Consistent thread title used uniformly across status popovers and approvals.
    static func taskTag(for thread: BrowserAskThread) -> String {
        let raw = (thread.title.isEmpty ? (thread.turns.last?.prompt ?? "Agents") : thread.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Agents" : raw
    }
}

/// Toolbar and sidebar button for Ask's live chats, present only while one works, waits, failed or
/// finished unseen, as Safari's Downloads button is. Its symbol says which, most urgent first, and its popover opens
/// only when the person presses it.
struct OrbitAgentBeadsButton: View {
    // MARK: - Variables

    let ohm: OhmIntelligenceHost?
    let controller: OrbitAgentBeadsController
    let currentSpaceID: UUID?

    private var ask: AskSessionStore? {
        ohm?.intelligence?.ask
    }

    private var statusSummaries: [AskShellThreadSummary] {
        controller.statusSummaries(in: ask, currentSpaceID: currentSpaceID)
    }

    /// Whether a chat calls for it.
    var isShown: Bool {
        !statusSummaries.isEmpty || controller.isPresented
    }

    private var isPopoverPresented: Binding<Bool> {
        Binding(
            get: { isShown && controller.isPresented },
            set: { controller.isPresented = $0 }
        )
    }

    // MARK: - Body

    var body: some View {
        let summaries = statusSummaries
        Group {
            if !summaries.isEmpty || controller.isPresented {
                let top = summaries.first?.lifecycleState ?? .unreadDone
                let label = top.summaryLabel(count: summaries.count { $0.lifecycleState == top })
                Button(action: press) {
                    Label {
                        Text(verbatim: label)
                    } icon: {
                        OrbitAskStatusMark(state: top).accessibilityHidden(true)
                    }
                    .labelStyle(.iconOnly)
                    .font(.system(size: 15))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(label)
                .ohmPopover(isPresented: isPopoverPresented, arrowEdge: .bottom) { popover }
                .accessibilityIdentifier("orbit-agent-beads")
                .accessibilityLabel(label)
            }
        }
    }

    // MARK: - Actions - Popover

    func press() {
        OrbitHaptics.alignment()
        controller.isPresented.toggle()
    }

    @ViewBuilder var popover: some View {
        if let ask {
            OrbitAgentBeadsPopover(
                summaries: statusSummaries,
                ask: ask,
                currentSpaceID: currentSpaceID,
                controller: controller
            )
            .accessibilityIdentifier("orbit-agent-beads-card")
        }
    }
}

/// Live chats in the shape of Safari's Downloads popover: a centered title with the bulk action in
/// the corner, rows of two lines between hairlines, and one filled symbol on the trailing side.
private struct OrbitAgentBeadsPopover: View {
    // MARK: - Variables

    let summaries: [AskShellThreadSummary]
    let ask: AskSessionStore
    let currentSpaceID: UUID?
    let controller: OrbitAgentBeadsController

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The popover's own window, by identity so the popover doesn't keep it alive.
    @State private var window: ObjectIdentifier?
    @State private var isOnScreen = true

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            Text("Agents")
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .overlay(alignment: .trailing) {
                    if summaries.count(where: \.canSettle) > 1 {
                        Button("Settle Done") {
                            ask.settleAllDone(in: currentSpaceID)
                            closeIfEmpty()
                        }
                        .controlSize(.small)
                        .padding(.trailing, 10)
                    }
                }
            Divider()

            if summaries.isEmpty {
                ContentUnavailableView("No Active Agents", systemImage: "sparkles")
                    .controlSize(.small)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(summaries) { summary in
                            VStack(spacing: 0) {
                                if summary.id != summaries.first?.id { Divider().padding(.leading, 44) }
                                OrbitAgentBeadRow(
                                    threadID: summary.id,
                                    ask: ask,
                                    controller: controller,
                                    onCloseIfEmpty: closeIfEmpty
                                )
                            }
                            .transition(.opacity)
                        }
                    }
                    .animation(
                        OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: summaries.map(\.id))
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 383)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13))
        .frame(width: 340)
        .environment(\.orbitAgentTimersRun, isOnScreen)
        .background {
            BrowserMacWindowAttachment(
                attach: { window = ObjectIdentifier($0) }, focusChanged: { _ in }, close: {})
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            guard let changed = note.object as? NSWindow, ObjectIdentifier(changed) == window else { return }
            let isVisible = changed.occlusionState.contains(.visible)
            if isOnScreen != isVisible { isOnScreen = isVisible }
        }
    }

    // MARK: - Actions

    private func closeIfEmpty() {
        if controller.statusSummaries(in: ask, currentSpaceID: currentSpaceID).isEmpty { controller.close() }
    }
}

/// Reads the live thread only while the popover is open so streaming deltas never invalidate the button or shell.
private struct OrbitAgentBeadRow: View {
    // MARK: - Variables

    let threadID: UUID
    let ask: AskSessionStore
    let controller: OrbitAgentBeadsController
    let onCloseIfEmpty: () -> Void

    // MARK: - Body

    var body: some View {
        if let thread = ask.thread(threadID) {
            let agents = ask.subagents(of: threadID).filter(\.isActive)
            VStack(spacing: 0) {
                chat(thread, agentCount: agents.count)
                card(for: thread)
                ForEach(agents) { agent($0) }
            }
            .padding(.bottom, agents.isEmpty ? 0 : 6)
        }
    }

    // MARK: - Actions - Rows

    private func chat(_ thread: BrowserAskThread, agentCount: Int) -> some View {
        let state = ask.effectiveLifecycleState(of: thread)
        return Button {
            open(thread.id)
        } label: {
            HStack(spacing: 8) {
                OrbitProviderIcon(providerID: thread.providerID ?? thread.turns.last?.providerID, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: OrbitAgentInsight.title(OrbitAgentBeadsController.taskTag(for: thread)))
                            .fontWeight(.medium)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        OrbitAgentTimer(
                            turn: thread.turns.last,
                            since: thread.isRunning ? nil : ask.waitingSince(for: thread.id)
                        )
                        .font(.system(size: 11))
                    }
                    OrbitAgentActivity(
                        thread: thread, state: state, agentCount: agentCount,
                        job: ask.awaitedBackgroundTasks(for: thread.id).first?.title, place: place(of: thread)
                    )
                    .font(.system(size: 11.5))
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 32)
            .padding(.vertical, 8)
            .contentShape(OrbitSidebarMetrics.rowShape)
        }
        .buttonStyle(SidebarActionStyle())
        .help("Open Chat")
        .overlay(alignment: .trailing) { action(for: thread).buttonStyle(.plain).padding(.trailing, 8) }
        .padding(.horizontal, 4)
        .contextMenu {
            Group {
                sidebarButton(thread.id)
                Divider()
                if ask.canSettle(thread) {
                    Button("Settle", systemImage: "checkmark.circle") { settle(thread.id) }
                } else if thread.isRunning {
                    Button("Stop", systemImage: "stop.circle") { ask.stop(thread.id) }
                } else if ask.canCancelPendingWork(in: thread) {
                    Button("Cancel", systemImage: "stop.circle") { ask.cancelAllPendingWork(in: thread.id) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    @ViewBuilder
    private func action(for thread: BrowserAskThread) -> some View {
        if ask.canSettle(thread) {
            PopoverRowButton(title: "Settle", symbol: "checkmark.circle.fill") { settle(thread.id) }
        } else if thread.isRunning {
            PopoverRowButton(title: "Stop", symbol: "stop.circle.fill") { ask.stop(thread.id) }
        } else if ask.canCancelPendingWork(in: thread) {
            PopoverRowButton(title: "Cancel", symbol: "stop.circle.fill") { ask.cancelAllPendingWork(in: thread.id) }
        }
    }

    /// One agent at work for the chat above it, on a single line.
    @ViewBuilder
    private func agent(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let child = ask.namedChat(item.childThreadID)
        Button {
            if let child { open(child.id) }
        } label: {
            HStack(spacing: 6) {
                OrbitProviderIcon(providerID: item.providerID, fallbackSymbol: "person.2", size: 14)
                HStack(spacing: 0) {
                    Text(verbatim: OrbitAgentInsight.title(item.title))
                    Text(verbatim: " · \(summary(of: item, child: child))").foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                OrbitAgentTimer(since: item.startedAt).font(.system(size: 11))
            }
            .font(.system(size: 11.5))
            .padding(.leading, 6)
            .padding(.trailing, 32)
            .frame(height: 24)
            .contentShape(OrbitSidebarMetrics.rowShape)
        }
        .buttonStyle(SidebarActionStyle())
        .disabled(child == nil)
        .help("Open Chat")
        .overlay(alignment: .trailing) {
            if child != nil || ask.thread(threadID)?.hostDeviceID == nil {
                PopoverRowButton(title: "Stop Subagent", symbol: "stop.circle.fill") {
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                }
                .imageScale(.small)
                .buttonStyle(.plain)
                .padding(.trailing, 9)
            }
        }
        .padding(.leading, 38)
        .padding(.trailing, 4)
        .contextMenu {
            Group {
                if let child { sidebarButton(child.id) }
                if child != nil || ask.thread(threadID)?.hostDeviceID == nil {
                    Button("Stop Subagent", systemImage: "stop.circle") {
                        ask.cancelSubagent(childThreadID: item.childThreadID)
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
        if let child { card(for: child) }
    }

    @ViewBuilder
    private func card(for thread: BrowserAskThread) -> some View {
        if let approval = thread.pendingApproval {
            OrbitApprovalCard(
                approval: OrbitAgentInsight.droppingRepeats(in: approval), thread: thread, ask: ask, hasSurface: false,
                accessibilityPrefix: "orbit-agent-approval",
                willPickFolder: { controller.close() }
            )
            .id(approval.id)
            .controlSize(.small)
            .padding(.leading, 44)
            .padding(.trailing, 12)
            .padding(.top, 2)
            .padding(.bottom, 10)
        }
    }

    private func sidebarButton(_ id: UUID) -> some View {
        Button("Open in Sidebar", systemImage: "sidebar.right") {
            controller.close()
            controller.onOpenInDrawer?(id)
        }
    }

    // MARK: - Actions

    private func open(_ id: UUID) {
        controller.close()
        controller.onOpenInTab?(id)
    }

    private func settle(_ id: UUID) {
        ask.settleThread(id)
        onCloseIfEmpty()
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

extension EnvironmentValues {
    /// Whether the window the timers are in shows on screen. They stand still while it doesn't.
    @Entry fileprivate var orbitAgentTimersRun = true
}

/// How long a chat has worked or waited, or worked in the end.
private struct OrbitAgentTimer: View {
    // MARK: - Variables

    var turn: BrowserAskTurn?
    /// When it began to wait, or an agent began to work.
    var since: Date?

    @Environment(\.orbitAgentTimersRun) private var isRunning

    // MARK: - Body

    var body: some View {
        Group {
            if let since {
                ticking { label($0.timeIntervalSince(since)) }
            } else if let turn, turn.state.isRunning {
                ticking { label(turn.worked(until: $0)) }
            } else if let turn, let end = turn.finishedAt {
                label(turn.worked(until: end))
            }
        }
        .monospacedDigit()
        .foregroundStyle(.tertiary)
        .fixedSize()
    }

    @ViewBuilder
    private func ticking(_ label: @escaping (Date) -> Text) -> some View {
        if isRunning {
            TimelineView(.periodic(from: .now, by: 1)) { label($0.date) }
        } else {
            label(.now)
        }
    }

    // MARK: - Actions

    private func label(_ duration: TimeInterval) -> Text {
        Text(
            Duration.seconds(max(1, duration.rounded())),
            format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }
}
