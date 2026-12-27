import OhmCore
import SwiftUI

/// Collapsible timeline of what an Ask turn thought, ran, and said across Mac, iPhone, and iPad.
struct OrbitAskWorkTimelineView: View, Equatable {
    // MARK: - Types

    enum Entry: Identifiable {
        case thought(id: String, text: String)
        case step(BrowserAskStep)
        var id: String {
            switch self {
            case .thought(let id, _): id
            case .step(let step): step.id
            }
        }
        var step: BrowserAskStep? { if case .step(let step) = self { step } else { nil } }
        var thought: String? { if case .thought(_, let text) = self { text } else { nil } }
    }
    enum Section: Identifiable {
        case message(id: String, text: String)
        case work([Entry])
        case chats([BrowserAskStep])
        case compaction(BrowserAskStep)
        var id: String {
            switch self {
            case .message(let id, _): id
            case .work(let entries): "work-\(entries.first?.id ?? "")"
            case .chats(let steps): "chats-\(steps.first?.id ?? "")"
            case .compaction(let step): "compaction-\(step.id)"
            }
        }
        /// Whether it is the turn's own work or words, which one of alone needs no group around it.
        var isWork: Bool {
            switch self {
            case .message, .work: true
            case .chats, .compaction: false
            }
        }
        var isActive: Bool {
            if case .work(let entries) = self { entries.contains { $0.step?.isActive == true } } else { false }
        }
    }

    // MARK: - Static Variables

    static let motion = OhmMotion.chrome
    /// How many of the pictures it looked at a folded turn shows.
    private static let maximumFoldedImages = 4

    /// Crisp, clipped top-anchored reveal for expanding and collapsing tool cards.
    static func reveal(reduceMotion: Bool) -> AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: OhmMotion.entranceScale, anchor: .top)),
                removal: .opacity)
    }

    /// For rows that take one another's place: the old one is gone at once, so the two never lie over each other.
    private static let replacing = AnyTransition.asymmetric(insertion: .opacity, removal: .identity)

    // MARK: - Variables

    let turn: BrowserAskTurn
    let hasReply: Bool
    let bodyFontSize: CGFloat
    let actions: OrbitAskStepActions
    /// Whether a folded turn lists the chats still at work for it, which the panel below the last turn may do instead.
    var showsCollapsedDelegatedRows = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.orbitAskHoldPlace) private var holdPlace
    @Environment(\.orbitAskQuoting) private var quoting
    @Environment(\.orbitAskLinks) private var links
    @Environment(\.orbitAskPlaces) private var places
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
        private var isNarrow: Bool { horizontalSizeClass == .compact }
    #else
        private let isNarrow = false
    #endif
    private var isExpanded: Bool { places?.isOpen("work", of: turn.id) == true }
    private var isMemoryExpanded: Bool { places?.isOpen("memory", of: turn.id) == true }
    /// Whether there is more to unfold than what a folded turn shows anyway.
    private var canExpand: Bool {
        !turn.reasoning.isEmpty || !turn.memoryReceipts.isEmpty
            || turn.steps.contains { !OrbitAskWorkSummary.isCompaction($0) }
    }
    /// Whether the turn is at work with no step of its own to say so.
    private var isThinking: Bool {
        turn.state.isRunning && !turn.isReconnecting && turn.pendingApprovals.isEmpty
            && !turn.steps.contains { $0.isActive && $0.delegated == nil } && !hasReply
    }

    // MARK: - Actions - Comparing

    nonisolated static func == (one: Self, other: Self) -> Bool {
        let (a, b) = (one.turn, other.turn)
        return one.hasReply == other.hasReply && one.bodyFontSize == other.bodyFontSize
            && one.showsCollapsedDelegatedRows == other.showsCollapsedDelegatedRows
            && one.actions.folder == other.actions.folder
            && a.id == b.id && a.state == b.state && a.isReconnecting == b.isReconnecting
            && a.endedByQuit == b.endedByQuit && a.isSteered == b.isSteered
            && a.startedAt == b.startedAt && a.finishedAt == b.finishedAt
            && a.waited == b.waited && a.waitingSince == b.waitingSince
            && a.pendingApprovals == b.pendingApprovals
            && a.memoryReceipts == b.memoryReceipts
            && a.reasoning == b.reasoning && a.steps == b.steps
            && (a.state.isRunning || a.reply == b.reply)
    }

    // MARK: - Body

    var body: some View {
        Group { if turn.state.isRunning || turn.hasWorkLog || !turn.memoryReceipts.isEmpty { content } }
            .environment(\.orbitAskSource, OrbitAskSource(.work, of: turn))
            .onChange(of: quoting?.goal, initial: true) {
                if let quote = $1?.quote, quote.turnID == turn.id { open(to: quote) }
            }
    }

    // MARK: - Actions - Labels

    private static func durationLabel(_ duration: TimeInterval) -> String {
        let total = max(1, Int(duration.rounded()))
        if total < 60 { return "\(total)s" }
        let (mins, secs) = total.quotientAndRemainder(dividingBy: 60)
        return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
    }
    private static func headerLabel(for turn: BrowserAskTurn, now: Date = .now) -> String {
        if turn.state.isRunning {
            let elapsed = durationLabel(turn.worked(until: now))
            return turn.isSteered
                ? String(localized: "Continuing for \(elapsed)") : String(localized: "Working for \(elapsed)")
        }
        if turn.endedByQuit { return String(localized: "Interrupted when Ohm quit") }
        let duration = turn.finishedAt.map { durationLabel(turn.worked(until: $0)) }
        if turn.state == .stopped {
            return duration.map { String(localized: "You stopped after \($0)") } ?? String(localized: "You stopped")
        }
        if let duration {
            return turn.isSteered
                ? String(localized: "Continued for \(duration)") : String(localized: "Worked for \(duration)")
        }
        let count = turn.steps.count
        if count == 0 {
            return turn.memoryReceipts.isEmpty ? String(localized: "Thought") : String(localized: "Used memory")
        }
        return count == 1 ? String(localized: "1 step") : String(localized: "\(count) steps")
    }

    // MARK: - Actions - Order

    /// The folded summary drops silent steps before passing us the turn. Recover only their narration
    /// offsets from the matching transcript so the agent's words stay messages when expanded.
    private var narratedTurn: BrowserAskTurn {
        guard !turn.reasoning.isEmpty, let links, links.turn.id == turn.id,
            let original = links.ask.threadMetadata(links.threadID)?.turns.last(where: { $0.id == turn.id }),
            original.steps.count > turn.steps.count, original.reasoning == turn.reasoning,
            original.steps.contains(where: { $0.narrationStart != nil && OrbitAskWorkSummary.isSilent($0) }),
            OrbitAskWorkSummary.withoutSilentSteps(original).steps == turn.steps
        else { return turn }
        return original
    }

    /// The turn's work in order. Thoughts and steps between two things the agent said make one section, named for
    /// what came first in it, so one that is open stays open as more comes in.
    static func sections(of turn: BrowserAskTurn) -> [Section] {
        var sections: [Section] = []
        // The section still growing, of work or of chats, which any other kind ends.
        var (work, chats) = ([Entry](), [BrowserAskStep]())
        func flush() {
            if !work.isEmpty { sections.append(.work(work)) }
            if !chats.isEmpty { sections.append(.chats(chats)) }
            (work, chats) = ([], [])
        }
        func add(_ entry: Entry) {
            if !chats.isEmpty { flush() }
            work.append(entry)
        }
        func add(chat step: BrowserAskStep) {
            if !work.isEmpty { flush() }
            chats.append(step)
        }
        func add(_ section: Section) {
            flush()
            sections.append(section)
        }
        func think(_ text: Substring, at offset: Int) {
            let thoughts = OrbitAskWorkSummary.thoughtBlocks(from: String(text)).reduce(into: [String]()) {
                if $0.isEmpty || $1.hasPrefix("**") { $0.append($1) } else { $0[$0.count - 1] += "\n\n" + $1 }
            }
            for (i, thought) in thoughts.enumerated() { add(.thought(id: "thought-\(offset)-\(i)", text: thought)) }
        }
        let reasoning = turn.reasoning
        var offset = 0
        var cursor = reasoning.startIndex
        func advance(to target: Int) -> Substring {
            guard target > offset else { return "" }
            let next =
                reasoning.index(cursor, offsetBy: target - offset, limitedBy: reasoning.endIndex) ?? reasoning.endIndex
            defer { (cursor, offset) = (next, target) }
            return reasoning[cursor..<next]
        }
        // What the agent told the person, by where it lies, so a step out of order can't turn it into a thought.
        var messages = turn.steps.compactMap { step -> Range<Int>? in
            guard let start = step.narrationStart, let end = step.reasoningOffset, start < end else { return nil }
            return start..<end
        }.sorted { $0.upperBound < $1.upperBound }[...]
        func tell(to end: Int) {
            while let message = messages.first, message.upperBound <= end {
                messages.removeFirst()
                guard message.upperBound > offset else { continue }
                let start = offset
                think(advance(to: max(start, message.lowerBound)), at: start)
                let text = advance(to: message.upperBound)
                if !text.isEmpty { add(.message(id: "message-\(message.upperBound)", text: String(text))) }
            }
            let start = offset
            think(advance(to: end), at: start)
        }
        // Turns saved before steps recorded offsets placed all thoughts first.
        let hasPlaces = turn.steps.contains { $0.reasoningOffset != nil }
        if !hasPlaces { think(reasoning[...], at: 0) }
        let hasTasks = turn.steps.contains { $0.delegated != nil }
        for step in turn.steps {
            // Consume the narration range above even when its save has no visible row.
            if hasPlaces, let end = step.reasoningOffset { tell(to: end) }
            if OrbitAskWorkSummary.isSilent(step) { continue }
            let isTaskCall =
                step.delegated == nil && OrbitAskWorkSummary.normalizedToolName(step.toolName) == "delegate_task"
            if isTaskCall, hasTasks, !step.isError { continue }
            if OrbitAskWorkSummary.isCompaction(step) {
                add(.compaction(step))
            } else if step.delegated != nil || step.chatID != nil {
                add(chat: step)
            } else {
                add(.step(step))
            }
        }
        if hasPlaces { think(reasoning[cursor...], at: offset) }
        flush()
        return sections
    }
    /// What stays in view below the folded rest while a turn is at work: its running steps, or else the thought it is
    /// on, which is over once the agent says something.
    static func live(in entries: [Entry], hasReply: Bool) -> [Entry] {
        let active = entries.filter { $0.step?.isActive == true }
        return active.isEmpty && !hasReply ? entries.suffix(1).filter { $0.thought != nil } : active
    }
    private static func viewedImages(in steps: [BrowserAskStep], folder: String?) -> [OrbitAskViewedImage] {
        var order: [String] = []
        var byPath: [String: OrbitAskViewedImage] = [:]
        for step in steps {
            guard let path = step.picture(in: folder) else { continue }
            let size = step.pictureSize.map { CGSize(width: $0.width, height: $0.height) }
            let existing = byPath[path]
            if existing == nil { order.append(path) }
            byPath[path] = OrbitAskViewedImage(
                path: path, size: size ?? existing?.size, finishedAt: step.finishedAt ?? existing?.finishedAt)
        }
        return order.compactMap { byPath[$0] }
    }

    // MARK: - Actions - Subviews

    private var header: some View {
        let isRunning = turn.state.isRunning
        func label(_ now: Date) -> some View {
            Text(verbatim: Self.headerLabel(for: turn, now: now)).font(OrbitAskStepMetrics.font)
                .monospacedDigit().lineLimit(1)
        }
        return Button {
            toggle { places?.toggle("work", of: turn.id) }
        } label: {
            HStack(spacing: 6) {
                if isRunning {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if isThinking {
                            OrbitActivityShimmer(reduceMotion: reduceMotion) { label(context.date) }
                        } else {
                            label(context.date).foregroundStyle(OrbitAskStepMetrics.quiet)
                        }
                    }
                } else {
                    label(.now).foregroundStyle(OrbitAskStepMetrics.quiet)
                    if canExpand { OrbitAskChevron(isOpen: isExpanded).transition(.opacity) }
                }
                Spacer(minLength: 8)
            }
            .frame(minHeight: OrbitAskStepMetrics.rowHeight).padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain).allowsHitTesting(!isRunning && canExpand)
        .accessibilityValue(isRunning || !canExpand ? Text(verbatim: "") : Text(isExpanded ? "Expanded" : "Collapsed"))
    }
    private var content: some View {
        let isRunning = turn.state.isRunning
        let showBody = isRunning || isExpanded
        let sections = showBody ? Self.sections(of: narratedTurn) : []
        let lastSectionID = sections.last?.id
        let workSectionCount = sections.count(where: \.isWork)
        let tasks = showBody ? [] : turn.steps.filter(showsFolded)
        let compaction = showBody ? nil : turn.steps.last(where: OrbitAskWorkSummary.isCompaction)
        let shownInReply = showBody ? Set<String>() : Set(OrbitAskMarkdown.files(in: turn.reply))
        let collapsedImages =
            showBody
            ? []
            : Self.viewedImages(in: turn.steps, folder: actions.folder).filter { !shownInReply.contains($0.path) }
        return VStack(alignment: .leading, spacing: 0) {
            header
            if showBody {
                VStack(alignment: .leading, spacing: 8) {
                    if !turn.memoryReceipts.isEmpty { memoryRow }
                    ForEach(sections) { section in
                        view(
                            of: section, isLatest: isRunning && (section.id == lastSectionID || section.isActive),
                            isAlone: !isRunning && workSectionCount == 1
                        ).transition(.opacity)
                    }
                }
                .padding(.bottom, isRunning ? 0 : 10)
                .clipped()
                .transition(Self.reveal(reduceMotion: reduceMotion))
            } else if !collapsedImages.isEmpty || !tasks.isEmpty || compaction != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if !collapsedImages.isEmpty { folded(collapsedImages) }
                    if !tasks.isEmpty { rows(of: tasks) }
                    if let compaction { divider(of: compaction) }
                }
                .padding(.bottom, 10).transition(.opacity)
            }
        }
        .padding(.horizontal, OrbitAskChatRow.margin).clipped().padding(.horizontal, -OrbitAskChatRow.margin)
    }
    private var memoryRow: some View {
        let receipts = turn.memoryReceipts
        let summary =
            receipts.count == 1
            ? receipts[0].title
            : String(localized: "\(receipts.count) notes")
        return VStack(alignment: .leading, spacing: 4) {
            OrbitAskStepRow(
                label: String(localized: "Used memory"),
                object: summary,
                isOpen: isMemoryExpanded,
                press: { toggle { places?.toggle("memory", of: turn.id) } }
            ) {
                Image(systemName: "brain.head.profile")
            }
            if isMemoryExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(receipts) { receipt in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: receipt.title)
                                .font(.orbitAsk(12, weight: .medium, iOS: .caption))
                                .foregroundStyle(.primary)
                            Text(
                                verbatim: receipt.scopeLabel.isEmpty
                                    ? receipt.matchReason : "\(receipt.scopeLabel) · \(receipt.matchReason)"
                            )
                            .font(.orbitAsk(11, iOS: .caption2))
                            .foregroundStyle(.secondary)
                            if let excerpt = receipt.excerpt, !excerpt.isEmpty {
                                Text(verbatim: excerpt)
                                    .font(.orbitAsk(11.5, iOS: .caption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(4)
                                    .textSelection(.enabled)
                                if actions.revealMemoryPath != nil
                                    || (turn.remoteMessageID == nil && actions.forgetMemory != nil)
                                {
                                    HStack(spacing: 10) {
                                        if let reveal = actions.revealMemoryPath, !receipt.filePath.isEmpty {
                                            Button("Show in Finder") { reveal(receipt.filePath) }
                                                .buttonStyle(.plain)
                                                .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
                                                .foregroundStyle(.secondary)
                                        }
                                        if turn.remoteMessageID == nil, let forget = actions.forgetMemory {
                                            Button("Forget") { forget(receipt.id) }
                                                .buttonStyle(.plain)
                                                .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
                                                .foregroundStyle(OhmStatusTone.danger.color)
                                        }
                                    }
                                    .padding(.top, 2)
                                }
                            } else {
                                Text(receipt.excerpt == nil ? "Stored on your Mac" : "Forgotten")
                                    .font(.orbitAsk(11, iOS: .caption2))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if receipt.id != receipts.last?.id { Divider() }
                    }
                }
                .padding(.leading, OrbitAskStepMetrics.indent)
                .padding(.bottom, 6)
                .clipped()
                .transition(Self.reveal(reduceMotion: reduceMotion))
            }
        }
    }

    private func folded(_ images: [OrbitAskViewedImage]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            OrbitAskViewedImagesView(images: Array(images.prefix(Self.maximumFoldedImages)))
            if images.count > Self.maximumFoldedImages {
                Button("Show All \(images.count)") { toggle { places?.setOpen("work", of: turn.id) } }
                    .buttonStyle(.plain).font(.orbitAsk(12, iOS: .caption)).foregroundStyle(.secondary)
                    .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
            }
        }
    }
    private func divider(of compaction: BrowserAskStep) -> some View {
        OrbitAskEventDivider(
            label: OrbitAskWorkSummary.label(of: compaction, isNamed: false), isActive: compaction.isActive
        )
        .frame(minHeight: OrbitAskStepMetrics.rowHeight)
    }
    @ViewBuilder
    private func view(of section: Section, isLatest: Bool, isAlone: Bool) -> some View {
        switch section {
        case .message(_, let text): OrbitAskMarkdownView(text: text, fontSize: bodyFontSize).padding(.vertical, 4)
        case .work(let entries):
            // Even one finished step folds when the agent starts speaking.
            let isSingleLive = entries.count == 1 && isLatest && !Self.live(in: entries, hasReply: hasReply).isEmpty
            if isAlone || isSingleLive {
                let images = Self.viewedImages(in: entries.compactMap(\.step), folder: actions.folder)
                let hidesSingleOpen =
                    entries.count == 1 && entries[0].step.map { places?.isOpen($0.id, of: turn.id) == true } == true
                VStack(alignment: .leading, spacing: OrbitAskStepMetrics.rowSpacing) {
                    rows(of: entries)
                    if !images.isEmpty, !hidesSingleOpen { OrbitAskViewedImagesView(images: images) }
                }
                .transition(Self.replacing)
            } else {
                group(section.id, entries, isLatest: isLatest).transition(Self.replacing)
            }
        case .chats(let steps): rows(of: steps)
        case .compaction(let step): divider(of: step)
        }
    }
    private func group(_ id: String, _ entries: [Entry], isLatest: Bool) -> some View {
        let isOpen = places?.isOpen(id, of: turn.id) == true
        let steps = entries.compactMap(\.step)
        let live = isLatest ? Self.live(in: entries, hasReply: hasReply) : []
        let folded = entries.filter { entry in !live.contains { $0.id == entry.id } }
        let summary = OrbitAskWorkSummary.describe(steps: folded.compactMap(\.step))
        let thought = isLatest && !isOpen ? folded.last?.thought.map(OrbitAskWorkSummary.thoughtLine) : nil
        let images = Self.viewedImages(in: steps, folder: actions.folder)
        return VStack(alignment: .leading, spacing: OrbitAskStepMetrics.rowSpacing) {
            if !folded.isEmpty {
                OrbitAskStepRow(
                    symbol: summary?.symbol ?? "brain", label: summary?.text ?? thought ?? String(localized: "Thought"),
                    lines: summary?.lines, time: steps.first?.startedAt, isOpen: isOpen
                ) { toggle { places?.toggle(id, of: turn.id) } }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: OrbitAskStepMetrics.rowSpacing) { rows(of: entries) }
                    .padding(.leading, OrbitAskStepMetrics.indent).environment(\.orbitAskStepsAreNarrow, isNarrow)
                    .clipped()
                    .transition(Self.reveal(reduceMotion: reduceMotion))
            } else {
                rows(of: live).transition(Self.replacing)
            }
            if !images.isEmpty { OrbitAskViewedImagesView(images: images) }
        }
    }
    private func rows(of chats: [BrowserAskStep]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(chats) { OrbitAskStepView(step: $0, turn: turn, actions: actions, toggle: toggle) }
        }
    }
    private func rows(of entries: [Entry]) -> some View {
        ForEach(entries) { entry in
            switch entry {
            case .thought(let id, let text): OrbitAskThoughtView(id: id, text: text, toggle: toggle)
            case .step(let step): OrbitAskStepView(step: step, turn: turn, actions: actions, toggle: toggle)
            }
        }
    }

    // MARK: - Actions

    /// Whether `step` gave a task away that a folded turn lists.
    private func showsFolded(_ step: BrowserAskStep) -> Bool {
        guard let task = step.delegated else { return false }
        return showsCollapsedDelegatedRows || (actions.ask?.latest(task) ?? task).state.hasEnded
    }
    private func open(to quote: ChatQuote) {
        for section in Self.sections(of: narratedTurn) {
            guard case .work(let entries) = section else { continue }
            let isIn = entries.contains {
                switch $0 {
                case .step(let step): quote.place == .step(step.id)
                case .thought(_, let text): quote.place == .work && OrbitAskThoughtView.has(quote, in: text)
                }
            }
            if isIn { places?.setOpen(section.id, of: turn.id) }
        }
        if quote.place != .prompt, quote.place != .reply { places?.setOpen("work", of: turn.id) }
    }
    private func toggle(_ change: () -> Void) {
        holdPlace()
        withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), change)
    }
}
