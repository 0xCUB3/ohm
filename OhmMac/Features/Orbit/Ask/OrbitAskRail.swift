import SwiftUI

/// Where in a chat the person reads: which of its turns are on show.
@MainActor
@Observable
final class OrbitAskRailPlace {
    // MARK: - Variables

    /// The turns on show, and the one whose prompt is the first there.
    private(set) var shown = 0..<0
    private(set) var current: Int?
    private(set) var isAtEnd = true
    /// Whether the chat is longer than its view, as a rail is of no use otherwise.
    private(set) var isLong = false
    @ObservationIgnored private var tops: [CGFloat] = []
    @ObservationIgnored private var startIndex = 0
    @ObservationIgnored private var viewportHeight: CGFloat = -1
    @ObservationIgnored private var lastRevision = -1
    @ObservationIgnored private var lastBucket = Int.min

    // MARK: - Actions

    /// Takes in where the chat is, quantized to coarse buckets so per-pixel scrolling doesn't rebuild the rail.
    /// `tops` says where the visible slice's turns start and is only queried when turn positions change.
    func move(
        to metrics: OrbitAskScrollFollow.Metrics, revision: Int = 0,
        tops measure: () -> (startIndex: Int, tops: [CGFloat])
    ) {
        let nextIsAtEnd = metrics.distanceFromBottom < 2
        let nextIsLong = metrics.contentHeight > metrics.viewportHeight + 1
        let positionsChanged = revision != lastRevision || tops.isEmpty
        let step = max(24, metrics.viewportHeight / 12)
        let bucket = Int((metrics.contentOffsetY / step).rounded())
        guard
            positionsChanged || metrics.viewportHeight != viewportHeight || bucket != lastBucket
                || nextIsAtEnd != isAtEnd || nextIsLong != isLong
        else { return }
        viewportHeight = metrics.viewportHeight
        if positionsChanged {
            let measured = measure()
            lastRevision = revision
            startIndex = measured.startIndex
            tops = measured.tops
        }
        lastBucket = bucket
        let top = metrics.contentOffsetY
        let bottom = top + metrics.viewportHeight
        // A turn lasts up to the next one, so a long reply keeps its mark.
        let localFirst = max(0, (tops.firstIndex { $0 > top } ?? tops.count) - 1)
        let localLast = max(localFirst, tops.firstIndex { $0 >= bottom } ?? tops.count)
        let isStart = tops.indices.contains(localFirst) && tops[localFirst] >= top - 1
        let localCurrent: Int? =
            tops.isEmpty ? nil : isStart || localFirst + 1 >= localLast ? localFirst : localFirst + 1
        let nextShown = (startIndex + localFirst)..<(startIndex + localLast)
        let nextCurrent = localCurrent.map { startIndex + $0 }
        if shown != nextShown { shown = nextShown }
        if current != nextCurrent { current = nextCurrent }
        if isAtEnd != nextIsAtEnd { isAtEnd = nextIsAtEnd }
        if isLong != nextIsLong { isLong = nextIsLong }
    }
}

/// A mark for each of the person's messages beside a wide chat. The pointer or the arrows look at them one by one, and a
/// click goes there.
struct OrbitAskRail: View {
    // MARK: - Static Variables

    /// The least room beside the text the rail shows in.
    private static let leastRoom: CGFloat = 48
    private static let inset: CGFloat = 32
    private static let spacing: CGFloat = 8
    /// Closer than this, marks run into one, so neighbors share one instead.
    private static let leastSpacing: CGFloat = 5
    private static let mark = CGSize(width: 24, height: 2)
    private static let arrow: CGFloat = 20

    // MARK: - Types

    private enum Part: Hashable {
        case marks
        case previous
        case next
    }

    // MARK: - Variables

    let turns: [BrowserAskTurn]
    let place: OrbitAskRailPlace
    let textWidth: CGFloat
    let go: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var looked: Int?
    @State private var hovered: Part?
    @FocusState private var focused: Part?

    private var active: Int? { looked.flatMap { turns.indices.contains($0) ? $0 : nil } }
    /// `place` still tells of the last chat, which may be longer, until this one is laid out.
    private var current: Int? { place.current.flatMap { turns.indices.contains($0) ? $0 : nil } }
    private var told: Int { active ?? current ?? 0 }
    private var previous: Int? { current.flatMap { $0 > 0 ? $0 - 1 : nil } }
    private var next: Int? { place.isAtEnd ? nil : current.flatMap { $0 + 1 < turns.count ? $0 + 1 : nil } }

    // MARK: - Body

    var body: some View {
        GeometryReader { pane in
            let room = (pane.size.width - textWidth) / 2
            let height = min(CGFloat(max(1, turns.count - 1)) * Self.spacing, max(64, pane.size.height - 236))
            if room >= Self.leastRoom {
                ZStack(alignment: .topLeading) {
                    marks(in: height)
                    arrow(.previous, to: previous, symbol: "chevron.up", title: "Previous Message", y: -Self.arrow - 6)
                    arrow(.next, to: next, symbol: "chevron.down", title: "Next Message", y: height + 6)
                }
                .frame(width: min(40, room - Self.inset), height: height, alignment: .topLeading)
                // Over the marks, which stay where they are.
                .overlay(alignment: .topLeading) {
                    if let active {
                        preview(of: turns[active]).offset(x: 32, y: position(of: active, in: height))
                    }
                }
                .position(x: Self.inset + min(40, room - Self.inset) / 2, y: pane.size.height / 2)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: looked)
        .animation(.easeOut(duration: 0.15), value: hovered)
    }

    // MARK: - Actions - Subviews

    private func marks(in height: CGFloat) -> some View {
        let count = min(turns.count, max(2, Int(height / Self.leastSpacing) + 1))
        func mark(of turn: Int) -> Int {
            count >= turns.count
                ? turn : Int((Double(turn) / Double(turns.count - 1) * Double(count - 1)).rounded())
        }
        let shown = Set(place.shown.map(mark))
        let lookedAt = active.map(mark)
        return ZStack(alignment: .topLeading) {
            ForEach(0..<count, id: \.self) { index in
                let distance = lookedAt.map { abs($0 - index) }
                Capsule()
                    .fill(.primary.opacity(distance == 0 ? 0.6 : shown.contains(index) ? 0.55 : 0.2))
                    .frame(width: Self.mark.width, height: Self.mark.height)
                    .scaleEffect(x: [0: 1, 1: 0.667, 2: 0.417][distance ?? 3] ?? 0.333, anchor: .leading)
                    .offset(y: height * CGFloat(index) / CGFloat(count - 1) - Self.mark.height / 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusable()
        .focusEffectDisabled()
        .focused($focused, equals: .marks)
        .onKeyPress(keys: [.upArrow, .downArrow, .home, .end, .return, .space, .escape], action: press)
        .onChange(of: focused) { _, part in looked = part == .marks ? current ?? 0 : nil }
        .accessibilityElement()
        .accessibilityLabel("Messages")
        .accessibilityValue(Text(verbatim: turns[told].displayPrompt))
        .accessibilityHint("Jumps to a message")
        .accessibilityAdjustableAction { look(by: $0 == .increment ? 1 : -1) }
        .accessibilityAction {
            go(turns[told].id)
            looked = nil
        }
        .accessibilityIdentifier("orbit-ask-rail")
        // Beside the marks rather than in them, so a click leaves the cursor in the message field.
        .overlay {
            Color.clear
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .padding(.vertical, -4)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): (looked, hovered) = (turn(at: point.y, in: height), .marks)
                    case .ended: (looked, hovered) = (nil, nil)
                    }
                }
                .onTapGesture { go(turns[turn(at: $0.y, in: height)].id) }
                .accessibilityHidden(true)
        }
    }

    /// One message on, seen while the pointer or the keyboard is there.
    private func arrow(
        _ part: Part, to turn: Int?, symbol: String, title: LocalizedStringKey, y: CGFloat
    ) -> some View {
        Button(title, systemImage: symbol) { if let turn { go(turns[turn].id) } }
            .labelStyle(.iconOnly)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(turn == nil ? .tertiary : .primary)
            .frame(width: Self.arrow, height: Self.arrow)
            .buttonStyle(OrbitPressButtonStyle(cornerRadius: 5, showsHoverFill: true))
            .contentShape(Rectangle())
            .disabled(turn == nil)
            .focused($focused, equals: part)
            .opacity(hovered == part || focused == part ? 1 : 0)
            .onHover { hovered = $0 ? part : nil }
            .help(title)
            .offset(x: 4 - Self.arrow / 2, y: y)
    }

    private func preview(of turn: BrowserAskTurn) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let prompt = turn.displayPrompt.isEmpty ? turn.quotes.first?.label ?? "" : turn.displayPrompt
        let reply = turn.plainReply
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: prompt.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            if !reply.isEmpty {
                Text(verbatim: reply).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
        // The chat's own words would show through glass alone.
        .background(Color(nsColor: .windowBackgroundColor), in: shape)
        .orbitFloatingSurface(in: shape, prominence: .popover)
        .fixedSize()
        // Centered on its mark, whatever it says.
        .frame(height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(
            reduceMotion
                ? .opacity
                : .opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale), anchor: .leading)))
    }

    // MARK: - Actions

    private func position(of turn: Int, in height: CGFloat) -> CGFloat {
        height * CGFloat(turn) / CGFloat(max(1, turns.count - 1))
    }

    private func turn(at y: CGFloat, in height: CGFloat) -> Int {
        Int((min(max(y / height, 0), 1) * CGFloat(turns.count - 1)).rounded())
    }

    private func look(by step: Int) {
        looked = min(max(told + step, 0), turns.count - 1)
    }

    private func press(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .upArrow: look(by: -1)
        case .downArrow: look(by: 1)
        case .home: looked = 0
        case .end: looked = turns.count - 1
        case .escape:
            guard looked != nil else { return .ignored }
            looked = nil
        default: go(turns[told].id)
        }
        return .handled
    }
}
