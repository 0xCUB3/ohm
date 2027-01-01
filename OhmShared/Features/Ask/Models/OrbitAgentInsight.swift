import Foundation
import OhmCore

/// What a chat is doing this moment, as one short line.
struct OrbitAgentInsight {
    // MARK: - Static Variables

    /// How much of the end of a long thought or reply is read, so each new word stays cheap.
    private static let tailLength = 2400
    private static let commandLength = 36
    private static let shellKeywords: Set = ["for", "while", "until", "if", "case", "function", "{", "[", "[["]

    // MARK: - Variables

    private let clankerMode: Bool
    var text: String
    /// The tool at work. A chat without one shows the mark of its state.
    var symbol: String?
    /// How many steps it is into its work, while it is on one.
    var step: Int?
    /// Whether the line names an action, which leaves room for where it happens, rather than the chat's own words.
    var isAction = false

    // MARK: - Initializers

    init(
        of thread: BrowserAskThread, state: BrowserAskLifecycleState, agentCount: Int = 0, job: String? = nil,
        clankerMode: Bool = false
    ) {
        self.clankerMode = clankerMode
        text = Self.shorteningAddresses(in: thread.shortLiveSummary)
        if let approval = thread.pendingApproval {
            text = Self.request(approval)
        } else if state == .needsInput {
            if !thread.hasPendingPrompt, thread.leftToPerson == nil {
                text = AgentTerminology.approval(1, clankerMode: clankerMode)
            }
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
        let steps = turn.steps.filter { $0.delegated == nil && !OrbitAskWorkSummary.isSilent($0) }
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
            text = AgentTerminology.waiting(on: agentCount, clankerMode: clankerMode)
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

    /// What `item` does or came to, whose chat is `child` where this device has it.
    @MainActor
    static func summary(
        of item: AskSessionStore.AskSubagentItem, child: BrowserAskThread?, in ask: AskSessionStore
    ) -> String {
        if item.needsApproval { return String(localized: "Needs approval") }
        guard let child else { return plain(item.summary) ?? item.state.title }
        return Self(
            of: child, state: ask.effectiveLifecycleState(of: child), clankerMode: AgentTerminology.shared.clankerMode
        ).text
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
