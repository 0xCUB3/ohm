import Foundation

extension AgentRun {
    // MARK: - Initializers

    /// What `chat` is to someone who isn't looking at it, or nil when nothing is at work in it, nothing of it is unread
    /// and nothing of it was read just now. With `isHidden`, as for a Space that takes unlocking, it says that much and
    /// none of its words.
    init?(
        _ chat: BrowserAskThread, isHidden: Bool, isWatched: Bool,
        lifecycleState: BrowserAskLifecycleState? = nil, now: Date = .now
    ) {
        guard !chat.isArchived, let turn = chat.turns.last else { return nil }
        let resolvedState = lifecycleState ?? chat.lifecycleState
        let endedJustNow = turn.finishedAt.map { now.timeIntervalSince($0) < Self.outcomeLife } ?? false
        var isSeen = false
        let state: State
        switch resolvedState {
        case .needsInput: state = .needsYou
        case .working, .waiting: state = .running
        case .unreachable: state = .unreachable
        case .failed where chat.hasUnread: state = .failed
        case .unreadDone: state = .finished
        case .failed where endedJustNow: (state, isSeen) = (.failed, true)
        case .active where endedJustNow && turn.state == .done: (state, isSeen) = (.finished, true)
        default: return nil
        }
        self.init(
            id: chat.remoteSessionID ?? chat.id, turnID: turn.id, state: state, startedAt: turn.startedAt,
            changedAt: turn.finishedAt ?? turn.waitingSince ?? turn.startedAt,
            question: chat.pendingApproval.map {
                Question(id: $0.id, summary: isHidden ? "" : $0.summary, takesYesOrNo: !isHidden && $0.takesYesOrNo)
            }
                ?? chat.pendingQuestion.map {
                    Question(id: $0.id, summary: isHidden ? "" : chat.questionPreview ?? "", takesYesOrNo: false)
                },
            isWatched: isWatched || isSeen)
        if isSeen { self.isSeen = true }
        if resolvedState == .waiting { waitsSince = turn.finishedAt ?? turn.startedAt }
        parentSessionID = chat.parentThreadID
        guard !isHidden else { return }
        title = chat.title
        workspaceName = chat.workspaceName.flatMap { $0.isEmpty ? nil : $0 }
        stepCount = turn.steps.isEmpty ? nil : turn.steps.count
        providerTitle = (turn.modelTitle ?? turn.providerID).flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(40))
        }
        if state == .needsYou, chat.hasPendingSecretPrompt {
            words = String(localized: "Waiting for private input")
        } else if resolvedState == .waiting {
            words = String(localized: "Waiting…")
        } else {
            let reply = state == .finished ? Self.truncatedSummary(turn.plainReply, limit: 180) : ""
            words = reply.isEmpty ? chat.shortLiveSummary : reply
        }
    }

    // MARK: - Actions

    /// Trims `text` to at most `limit` characters on a word boundary so finished summaries never cut off mid-word.
    private static func truncatedSummary(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let prefix = trimmed.prefix(limit - 1)
        let cut =
            if let space = prefix.lastIndex(where: \.isWhitespace),
                prefix.distance(from: prefix.startIndex, to: space) > limit / 2
            {
                prefix[..<space]
            } else {
                prefix
            }
        return cut.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ",;:—-"))) + "…"
    }
}

extension BrowserAskApproval {
    /// Whether Allow or Don't Allow is all there is to it. A payment and a sign-in are answered in their own words, a
    /// missing folder is chosen, and an app's access is given in System Settings, all in the chat.
    /// A saved sign-in waits for the chat as well, which asks the device's owner who they are first.
    var takesYesOrNo: Bool {
        actionVerb == nil && kind != .workspaceMissing && app?.opensSettings != true && !usesSavedSignIn
    }
}

extension BrowserAskTurn {
    /// What the reply says first, without its Markdown. Ask's own parser reads it, so amounts such as $90 stay intact.
    var plainReply: String {
        var collected = ""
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
            let cleaned = (parsed.map { String($0.characters) } ?? text).split(whereSeparator: \.isWhitespace).joined(
                separator: " ")
            guard !cleaned.isEmpty else { continue }
            if collected.isEmpty {
                collected = cleaned
                if collected.count >= 48 { return collected }
            } else {
                let separator = collected.last.map { ".!?:".contains($0) } == true ? " " : ": "
                return collected + separator + cleaned
            }
        }
        return collected
    }
}
