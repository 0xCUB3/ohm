import OhmCore
import SwiftUI

/// What a turn did, on the Mac and on iPhone and iPad. A finished one is a line that opens to its messages and, between
/// them, what the agent thought and did, each opening in place. While it works, its latest steps show below.
struct OrbitAskWorkTimelineView: View, Equatable {
    // MARK: - Types

    /// One thing that happened between two messages.
    private enum Entry: Identifiable {
        case thought(id: String, text: String)
        case step(BrowserAskStep)

        var id: String {
            switch self {
            case .thought(let id, _): id
            case .step(let step): step.id
            }
        }
        var step: BrowserAskStep? { if case .step(let step) = self { step } else { nil } }
    }

    private enum Section: Identifiable {
        case message(id: String, text: String)
        case work([Entry])
        /// Chats the agent handed work to, which are never folded away.
        case chats([BrowserAskStep])

        var id: String {
            switch self {
            case .message(let id, _): id
            case .work(let entries): "work-\(entries.first?.id ?? "")"
            case .chats(let steps): "chats-\(steps.first?.id ?? "")"
            }
        }
        var isChats: Bool { if case .chats = self { true } else { false } }
        var isActive: Bool {
            if case .work(let entries) = self { entries.contains { $0.step?.isActive == true } } else { false }
        }
    }

    // MARK: - Static Variables

    static let motion = Animation.smooth(duration: 0.26)

    // MARK: - Variables

    let turn: BrowserAskTurn
    /// Whether the reply shows yet.
    let hasReply: Bool
    let bodyFontSize: CGFloat
    let actions: OrbitAskStepActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.orbitAskHoldPlace) private var holdPlace
    @Environment(\.orbitAskQuoting) private var quoting
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
        private var isNarrow: Bool { horizontalSizeClass == .compact }
    #else
        private let isNarrow = false
    #endif
    @Environment(\.orbitAskPlaces) private var places

    /// The turn without a reply still being written, of which the timeline says nothing.
    nonisolated private var log: BrowserAskTurn {
        var turn = turn
        if turn.state.isRunning { turn.reply = "" }
        return turn
    }
    private var isExpanded: Bool { places?.isOpen("work", of: turn.id) == true }

    private var showsThinkingIndicator: Bool {
        turn.state.isRunning && !turn.isReconnecting && turn.pendingApprovals.isEmpty
            && !turn.steps.contains { $0.isActive && $0.delegated == nil } && !hasReply
    }

    // MARK: - Actions - Comparing

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.hasReply == other.hasReply && one.bodyFontSize == other.bodyFontSize
            && one.actions.folder == other.actions.folder && one.log == other.log
    }

    // MARK: - Body

    var body: some View {
        Group {
            if turn.state.isRunning || turn.hasWorkLog { content }
        }
        .environment(\.orbitAskSource, OrbitAskSource(.work, of: turn))
        .onChange(of: quoting?.goal, initial: true) {
            if let quote = $1?.quote, quote.turnID == turn.id { open(to: quote) }
        }
    }

    // MARK: - Actions - Labels

    private static func durationLabel(_ duration: TimeInterval) -> String {
        let total = max(1, Int(duration.rounded()))
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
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
        if count == 0 { return String(localized: "Thought") }
        return count == 1 ? String(localized: "1 step") : String(localized: "\(count) steps")
    }

    // MARK: - Actions - Order

    /// The turn's messages, thoughts and steps in the order they came.
    private static func sections(of turn: BrowserAskTurn) -> [Section] {
        var sections: [Section] = []
        func add(_ entry: Entry) {
            if case .work(let entries)? = sections.last {
                sections[sections.count - 1] = .work(entries + [entry])
            } else {
                sections.append(.work([entry]))
            }
        }
        func think(_ text: Substring, at offset: Int) {
            // A thought starts at its title, and the paragraphs below belong to it.
            var thoughts: [String] = []
            for block in OrbitAskWorkSummary.thoughtBlocks(from: String(text)) {
                if thoughts.isEmpty || block.hasPrefix("**") {
                    thoughts.append(block)
                } else {
                    thoughts[thoughts.count - 1] += "\n\n" + block
                }
            }
            for (index, thought) in thoughts.enumerated() {
                add(.thought(id: "thought-\(offset)-\(index)", text: thought))
            }
        }

        let reasoning = turn.reasoning
        var offset = 0
        var cursor = reasoning.startIndex
        /// Moves on to `target`, counted in characters, and hands over what it passed.
        func advance(to target: Int) -> Substring {
            guard target > offset else { return "" }
            let next =
                reasoning.index(cursor, offsetBy: target - offset, limitedBy: reasoning.endIndex) ?? reasoning.endIndex
            defer { (cursor, offset) = (next, target) }
            return reasoning[cursor..<next]
        }
        // Turns saved before a step kept its place had all their thoughts first.
        let hasPlaces = turn.steps.contains { $0.reasoningOffset != nil }
        if !hasPlaces { think(reasoning[...], at: 0) }
        // The call that gave a task away goes without saying beside the task.
        let hasTasks = turn.steps.contains { $0.delegated != nil }
        for step in turn.steps {
            if hasPlaces, let end = step.reasoningOffset, end > offset {
                let start = offset
                think(advance(to: min(end, max(offset, step.narrationStart ?? end))), at: start)
                let message = advance(to: end)
                if !message.isEmpty { sections.append(.message(id: "message-\(end)", text: String(message))) }
            }
            let isTaskCall =
                step.delegated == nil && OrbitAskWorkSummary.normalizedToolName(step.toolName) == "delegate_task"
            if isTaskCall, hasTasks, !step.isError { continue }
            if step.delegated != nil || step.chatID != nil {
                if case .chats(let steps)? = sections.last {
                    sections[sections.count - 1] = .chats(steps + [step])
                } else {
                    sections.append(.chats([step]))
                }
            } else {
                add(.step(step))
            }
        }
        if hasPlaces { think(reasoning[cursor...], at: offset) }
        return sections
    }

    /// Deduplicated images read by completed non-failed steps, in first-seen order.
    private static func viewedImages(in steps: [BrowserAskStep], folder: String?) -> [OrbitAskViewedImage] {
        var order: [String] = []
        var byPath: [String: OrbitAskViewedImage] = [:]
        for step in steps {
            guard let path = step.picture(in: folder) else { continue }
            let size = step.pictureSize.map { CGSize(width: $0.width, height: $0.height) }
            if let existing = byPath[path] {
                byPath[path] = OrbitAskViewedImage(
                    path: path, size: size ?? existing.size, finishedAt: step.finishedAt ?? existing.finishedAt)
            } else {
                order.append(path)
                byPath[path] = OrbitAskViewedImage(path: path, size: size, finishedAt: step.finishedAt)
            }
        }
        return order.compactMap { byPath[$0] }
    }

    // MARK: - Actions - Subviews

    private func headerText(now: Date) -> some View {
        Text(verbatim: Self.headerLabel(for: turn, now: now))
            .font(OrbitAskStepMetrics.font)
            .foregroundStyle(OrbitAskStepMetrics.quiet)
            .monospacedDigit()
            .lineLimit(1)
    }

    /// The line over the work, which says how long it has taken and later opens it.
    private var header: some View {
        let isRunning = turn.state.isRunning
        return Button {
            toggle { places?.toggle("work", of: turn.id) }
        } label: {
            HStack(spacing: 6) {
                if isRunning {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        headerText(now: context.date)
                    }
                } else {
                    headerText(now: .now)
                }
                if !isRunning { OrbitAskChevron(isOpen: isExpanded).transition(.opacity) }
                Spacer(minLength: 8)
            }
            .frame(minHeight: OrbitAskStepMetrics.rowHeight)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isRunning)
        .accessibilityValue(isRunning ? Text(verbatim: "") : Text(isExpanded ? "Expanded" : "Collapsed"))
    }

    private var content: some View {
        let isRunning = turn.state.isRunning
        let sections = isRunning || isExpanded ? Self.sections(of: turn) : []
        let tasks = turn.steps.filter { $0.delegated != nil }
        var collapsedImages =
            isRunning || isExpanded ? [] : Self.viewedImages(in: turn.steps, folder: actions.folder)
        if !collapsedImages.isEmpty {
            let shownInReply = Set(OrbitAskMarkdown.files(in: turn.reply))
            collapsedImages.removeAll { shownInReply.contains($0.path) }
        }
        return VStack(alignment: .leading, spacing: 0) {
            header
            if isRunning || isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sections) { section in
                        // A turn that only thought and acted has nothing else to open.
                        view(
                            of: section, isLatest: isRunning && (section.id == sections.last?.id || section.isActive),
                            isAlone: !isRunning && sections.count { !$0.isChats } == 1
                        )
                        .transition(.opacity)
                    }
                    if showsThinkingIndicator {
                        OrbitActivityShimmer(reduceMotion: reduceMotion) {
                            Text("Thinking").font(OrbitAskStepMetrics.font).lineLimit(1)
                        }
                        .frame(minHeight: OrbitAskStepMetrics.rowHeight, alignment: .leading)
                        .transition(.opacity)
                    }
                }
                .padding(.bottom, isRunning ? 0 : 10)
                .transition(.opacity)
            } else if !collapsedImages.isEmpty || !tasks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !collapsedImages.isEmpty {
                        OrbitAskViewedImagesView(images: collapsedImages)
                    }
                    if !tasks.isEmpty {
                        // They can go on after the turn, and nothing else leads to their chats.
                        rows(of: tasks)
                    }
                }
                .padding(.bottom, 10)
                .transition(.opacity)
            }
            if !isRunning { Divider().transition(.opacity) }
        }
        // The highlight of a chat's row reaches a little past the words.
        .padding(.horizontal, OrbitAskChatRow.margin)
        .clipped()
        .padding(.horizontal, -OrbitAskChatRow.margin)
    }

    @ViewBuilder
    private func view(of section: Section, isLatest: Bool, isAlone: Bool) -> some View {
        switch section {
        case .message(_, let text):
            OrbitAskMarkdownView(text: text, fontSize: bodyFontSize).padding(.vertical, 4)
        case .work(let entries):
            if isAlone || entries.count == 1 {
                let images = Self.viewedImages(in: entries.compactMap(\.step), folder: actions.folder)
                let hidesSingleOpen =
                    entries.count == 1 && entries[0].step.map { places?.isOpen($0.id, of: turn.id) == true } == true
                VStack(alignment: .leading, spacing: OrbitAskStepMetrics.rowSpacing) {
                    rows(of: entries)
                    if !images.isEmpty, !hidesSingleOpen {
                        OrbitAskViewedImagesView(images: images)
                    }
                }
            } else {
                group(section.id, entries, isLatest: isLatest)
            }
        case .chats(let steps): rows(of: steps)
        }
    }

    /// Several things told as one, such as "Ran 2 commands". The latest group of a turn that works shows below its line
    /// what the agent thinks and does right now.
    private func group(_ id: String, _ entries: [Entry], isLatest: Bool) -> some View {
        let isOpen = places?.isOpen(id, of: turn.id) == true
        let steps = entries.compactMap(\.step)
        let active = steps.filter(\.isActive)
        let told = isLatest ? steps.filter { !$0.isActive } : steps
        let summary = OrbitAskWorkSummary.describe(steps: told)
        let images = Self.viewedImages(in: steps, folder: actions.folder)
        return VStack(alignment: .leading, spacing: OrbitAskStepMetrics.rowSpacing) {
            if summary != nil || !isLatest {
                OrbitAskStepRow(
                    symbol: summary?.symbol ?? "brain", label: summary?.text ?? String(localized: "Thought"),
                    lines: summary?.lines, time: steps.first?.startedAt, isOpen: isOpen
                ) {
                    toggle { places?.toggle(id, of: turn.id) }
                }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: OrbitAskStepMetrics.rowSpacing) { rows(of: entries) }
                    .padding(.leading, OrbitAskStepMetrics.indent)
                    .environment(\.orbitAskStepsAreNarrow, isNarrow)
                    .transition(.opacity)
            } else if isLatest {
                if case .thought(_, let text)? = entries.last { rows(of: [.thought(id: "latest", text: text)]) }
                ForEach(active) { OrbitAskStepView(step: $0, turn: turn, actions: actions, toggle: toggle) }
            }
            if !images.isEmpty {
                OrbitAskViewedImagesView(images: images)
            }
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

    /// Opens what `quote` is in. Its step or thought opens itself.
    private func open(to quote: ChatQuote) {
        for section in Self.sections(of: turn) {
            guard case .work(let entries) = section else { continue }
            let isIn = entries.contains { entry in
                switch entry {
                case .step(let step): quote.place == .step(step.id)
                case .thought(_, let text): quote.place == .work && OrbitAskThoughtView.has(quote, in: text)
                }
            }
            if isIn { places?.setOpen(section.id, of: turn.id) }
        }
        if quote.place != .prompt, quote.place != .reply { places?.setOpen("work", of: turn.id) }
    }

    /// Opens or closes something in place: what the person pressed stays under the pointer.
    private func toggle(_ change: () -> Void) {
        holdPlace()
        withAnimation(reduceMotion ? nil : Self.motion, change)
    }
}
