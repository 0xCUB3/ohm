import Foundation

extension AgentRun {
    // MARK: - Initializers

    /// What `chat` is to someone who isn't looking at it, or nil when nothing is at work in it and nothing of it is
    /// unread. With `isHidden`, as for a Space that takes unlocking, it says that much and none of its words.
    init?(_ chat: BrowserAskThread, isHidden: Bool, isWatched: Bool) {
        guard !chat.isArchived, let turn = chat.turns.last else { return nil }
        let state: State
        switch chat.lifecycleState {
        case .needsInput: state = .needsYou
        case .working: state = .running
        case .unreachable: state = .unreachable
        case .failed where chat.hasUnread: state = .failed
        case .unreadDone: state = .finished
        default: return nil
        }
        self.init(
            id: chat.remoteSessionID ?? chat.id, turnID: turn.id, state: state, startedAt: turn.startedAt,
            changedAt: turn.finishedAt ?? turn.waitingSince ?? turn.startedAt,
            question: chat.pendingApproval.map {
                Question(id: $0.id, summary: isHidden ? "" : $0.summary, takesYesOrNo: $0.takesYesOrNo)
            },
            isWatched: isWatched)
        guard !isHidden else { return }
        title = chat.title
        let reply = state == .finished ? String(turn.plainReply.prefix(160)) : ""
        words = reply.isEmpty ? chat.shortLiveSummary : reply
    }
}

extension BrowserAskApproval {
    /// Whether Allow or Don't Allow is all there is to it. A payment and a sign-in are answered in their own words, a
    /// missing folder is chosen, and an app's access is given in System Settings, all in the chat.
    var takesYesOrNo: Bool { actionVerb == nil && kind != .workspaceMissing && app?.opensSettings != true }
}

extension BrowserAskTurn {
    /// What the reply says first, without its Markdown. Ask's own parser reads it, so amounts such as $90 stay intact.
    var plainReply: String {
        for block in BrowserAskMathParser.blocks(in: String(reply.prefix(2400))) {
            let prose: String
            switch block {
            case .heading(_, let title), .paragraph(let title): prose = title
            case .list(let items): prose = items.first?.text ?? ""
            case .displayMath, .code, .table, .pictures, .details, .divider: continue
            }
            let text = BrowserAskMathParser.inlineSegments(in: prose).map { segment in
                switch segment {
                case .markdown(let text): return text
                case .math(let formula, _): return formula.contains("\\") ? "…" : formula
                }
            }.joined()
            guard !text.isEmpty else { continue }
            let parsed = try? AttributedString(
                markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            return (parsed.map { String($0.characters) } ?? text).split(whereSeparator: \.isWhitespace).joined(
                separator: " ")
        }
        return ""
    }
}
