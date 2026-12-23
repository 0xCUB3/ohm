import OhmCore
import SwiftUI

/// What a turn did, on the Mac and on iPhone and iPad. A finished one is a line that opens to its messages and, between
/// them, what the agent thought and did, each opening in place. While it works, its latest steps show below.
struct OrbitAskWorkTimelineView: View {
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

        var id: String {
            switch self {
            case .message(let id, _): id
            case .work(let entries): "work-\(entries.first?.id ?? "")"
            }
        }
    }

    // MARK: - Variables

    let turn: BrowserAskTurn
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

    private var isExpanded: Bool { places?.isOpen("work", of: turn.id) == true }

    private var showsThinkingIndicator: Bool {
        turn.state.isRunning && !turn.isReconnecting && turn.pendingApprovals.isEmpty
            && !turn.steps.contains(where: \.isActive) && !turn.reply.contains { !$0.isWhitespace }
    }

    // MARK: - Body

    var body: some View {
        Group {
            if turn.state.isRunning {
                liveTimeline
            } else if turn.hasWorkLog {
                finishedTimeline
            }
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
        for step in turn.steps {
            if hasPlaces, let end = step.reasoningOffset, end > offset {
                let start = offset
                think(advance(to: min(end, max(offset, step.narrationStart ?? end))), at: start)
                let message = advance(to: end)
                if !message.isEmpty { sections.append(.message(id: "message-\(end)", text: String(message))) }
            }
            add(.step(step))
        }
        if hasPlaces { think(reasoning[cursor...], at: offset) }
        return sections
    }

    // MARK: - Actions - Subviews

    private var liveTimeline: some View {
        let sections = Self.sections(of: turn)
        return VStack(alignment: .leading, spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(verbatim: Self.headerLabel(for: turn, now: context.date))
                    .font(OrbitAskStepMetrics.font)
                    .foregroundStyle(OrbitAskStepMetrics.quiet)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(minHeight: OrbitAskStepMetrics.rowHeight)
            ForEach(sections) { section in
                view(of: section, isLatest: section.id == sections.last?.id, isAlone: false)
            }
            if showsThinkingIndicator {
                OrbitActivityShimmer(reduceMotion: reduceMotion) {
                    Text("Thinking").font(OrbitAskStepMetrics.font).lineLimit(1)
                }
                .frame(minHeight: OrbitAskStepMetrics.rowHeight, alignment: .leading)
            }
        }
    }

    private var finishedTimeline: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                toggle { places?.toggle("work", of: turn.id) }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: Self.headerLabel(for: turn))
                        .font(OrbitAskStepMetrics.font)
                        .foregroundStyle(OrbitAskStepMetrics.quiet)
                        .monospacedDigit()
                        .lineLimit(1)
                    OrbitAskChevron(isOpen: isExpanded)
                    Spacer(minLength: 8)
                }
                .frame(minHeight: OrbitAskStepMetrics.rowHeight)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))

            if isExpanded {
                let sections = Self.sections(of: turn)
                VStack(alignment: .leading, spacing: 8) {
                    // A turn that only thought and acted has nothing else to open.
                    ForEach(sections) { view(of: $0, isLatest: false, isAlone: sections.count == 1) }
                }
                .padding(.top, 2)
                .padding(.bottom, 10)
                .transition(.opacity)
            }
            Divider()
        }
        .clipped()
    }

    @ViewBuilder
    private func view(of section: Section, isLatest: Bool, isAlone: Bool) -> some View {
        switch section {
        case .message(_, let text):
            OrbitAskMarkdownView(text: text, fontSize: bodyFontSize).padding(.vertical, 4)
        case .work(let entries):
            if isAlone || entries.count == 1 {
                VStack(alignment: .leading, spacing: OrbitAskStepMetrics.rowSpacing) { rows(of: entries) }
            } else {
                group(section.id, entries, isLatest: isLatest)
            }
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
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22), change)
    }
}
