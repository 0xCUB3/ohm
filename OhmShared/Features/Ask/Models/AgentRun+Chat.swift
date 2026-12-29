import Foundation

extension AgentRun {
    // MARK: - Initializers

    /// What `chat` is to someone who isn't looking at it, or nil when nothing is at work in it, nothing of it is unread
    /// and nothing of it ended just now. With `isHidden`, as for a Space that takes unlocking, it says that much and
    /// none of its words.
    @MainActor
    init?(_ chat: BrowserAskThread, in ask: AskSessionStore, isHidden: Bool, now: Date = .now) {
        guard !chat.isArchived, let turn = chat.turns.last else { return nil }
        let lifecycle = ask.effectiveLifecycleState(of: chat)
        let endedJustNow = turn.finishedAt.map { now.timeIntervalSince($0) < Self.outcomeLife } ?? false
        // A stopped turn has no outcome to read, even in a chat marked unread by hand.
        let wasStopped = turn.state == .stopped && [.active, .unreadDone].contains(lifecycle)
        var isSeen = false
        let state: State
        switch lifecycle {
        case .needsInput: state = .needsYou
        case .working, .waiting: state = .running
        case .unreachable: state = .unreachable
        case _ where wasStopped:
            guard endedJustNow else { return nil }
            (state, isSeen) = (turn.endedByQuit ? .failed : .finished, true)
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
            isWatched: ask.isViewedOnScreen(chat.id) || isSeen)
        if isSeen { self.isSeen = true }
        if wasStopped, !turn.endedByQuit { isStopped = true }
        if turn.waited > 0 { waited = turn.waited }
        if lifecycle == .waiting { waitsSince = turn.finishedAt ?? turn.startedAt }
        // Its Mac's own ID for the chat that gave it its task, as `id` is.
        parentSessionID = chat.parentThreadID.map { ask.threadMetadata($0)?.remoteSessionID ?? $0 }
        guard !isHidden else { return }
        title = OrbitAgentInsight.title(chat.title)
        workspaceName = chat.workspaceName.flatMap { $0.isEmpty ? nil : $0 }
        stepCount = turn.steps.isEmpty ? nil : turn.steps.count
        providerTitle = (turn.modelTitle ?? turn.providerID).flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(40))
        }
        words = Self.words(of: chat, turn: turn, lifecycle: lifecycle, in: ask)
    }

    // MARK: - Actions

    /// What `chat` asks, came to or does now, in the words the rest of Ohm has for it.
    @MainActor
    private static func words(
        of chat: BrowserAskThread, turn: BrowserAskTurn, lifecycle: BrowserAskLifecycleState, in ask: AskSessionStore
    ) -> String {
        // Whoever answers from outside the chat has nothing else to go by, so a question is told as it was asked.
        if chat.pendingApproval != nil || chat.hasPendingPrompt || chat.leftToPerson != nil {
            return chat.shortLiveSummary
        }
        if !chat.isRunning, turn.state.endedEarly, lifecycle != .waiting { return chat.shortLiveSummary }
        if lifecycle == .unreadDone || lifecycle == .active {
            let reply = truncatedSummary(turn.plainReply, limit: 180)
            if !reply.isEmpty { return reply }
        }
        return OrbitAgentInsight(
            of: chat, state: lifecycle, agentCount: ask.subagentSummary(for: chat.id).activeCount,
            job: ask.awaitedBackgroundTasks(for: chat.id).first?.title
        ).text
    }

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
    /// A saved sign-in waits for the chat as well, which asks the device's owner who they are first, and a check that
    /// only a person passes is done on its page.
    var takesYesOrNo: Bool {
        actionVerb == nil && kind != .workspaceMissing && app?.opensSettings != true && !usesSavedSignIn
            && !waitsForPerson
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
