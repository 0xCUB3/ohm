import Observation
import QuartzCore
import SwiftUI

/// How a chat's reply comes in while it is written: how much of it shows, and the words still fading in. One clock
/// drives all of it, and stands still once nothing moves.
@MainActor
@Observable
final class OrbitAskPace: NSObject {
    // MARK: - Static Variables

    /// How long a word takes to come in.
    nonisolated static let fade = 0.24
    /// The fewest seconds between two changes of what shows, which the fade makes one movement of.
    private static let step = 1.0 / 15

    // MARK: - Variables

    /// The turn that is coming in, and what its reply shows. Only that turn reads the second, which changes all the time.
    private var turnID: UUID?
    private var shown = "" {
        didSet { if isBlank != shown.isEmpty { isBlank = shown.isEmpty } }
    }
    private var isBlank = true
    @ObservationIgnored private var pacer = OrbitAskPacer()
    @ObservationIgnored private var reply = ""
    @ObservationIgnored private var isWriting = false
    /// Moves the chat on toward its end by some seconds, and answers whether it still has to go on.
    @ObservationIgnored var glides: ((Double) -> Bool)?
    @ObservationIgnored private(set) var isGliding = false
    @ObservationIgnored private var frame: CFTimeInterval = 0
    @ObservationIgnored private let fading = NSHashTable<OrbitAskTextView>.weakObjects()
    @ObservationIgnored private var clock: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0

    // MARK: - Actions

    /// Takes in what `turn` says by now.
    func follow(_ turn: BrowserAskTurn) {
        guard turn.state.isRunning else {
            // The rest of a finished reply shows at once, as `reply(of:)` has it.
            if turnID == turn.id {
                isWriting = false
                start()
            }
            return
        }
        if turnID != turn.id || !turn.reply.hasPrefix(reply) {
            // What a chat opened midway says by then is there already, and so are words that turned out to come before
            // another step.
            pacer = OrbitAskPacer(shown: turn.reply.utf8.count)
            (turnID, shown) = (turn.id, turn.reply)
        }
        (reply, isWriting) = (turn.reply, true)
        start()
    }

    /// What `turn`'s reply shows now.
    func reply(of turn: BrowserAskTurn) -> String {
        guard turn.state.isRunning else { return turn.reply }
        return turnID == turn.id ? shown : turn.reply
    }

    /// Whether any of `turn`'s reply shows, which changes once while all of it comes in.
    func hasReply(_ turn: BrowserAskTurn) -> Bool {
        turn.state.isRunning && turnID == turn.id ? !isBlank : !turn.reply.isEmpty
    }

    /// Whether what `turn` says comes in rather than being there.
    func isComing(_ turn: BrowserAskTurn) -> Bool { turn.state.isRunning || turnID == turn.id }

    /// Has the words `text` just got fade in.
    func fadeIn(_ text: OrbitAskTextView) {
        fading.add(text)
        start()
    }

    /// Has the chat move to its end with the words.
    func glide() {
        isGliding = true
        start()
    }

    /// Stops gliding toward the end immediately when the user scrolls away.
    func stopGliding() {
        isGliding = false
    }

    // MARK: - Actions - Clock

    private func start() {
        guard clock == nil else { return }
        (last, frame) = (0, 0)
        clock = OrbitAskSpaceView.clock(target: self, selector: #selector(tick))
        clock?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ clock: CADisplayLink) {
        let now = CACurrentMediaTime()
        if isGliding { isGliding = glides?(min(frame == 0 ? 1.0 / 60 : now - frame, 0.05)) == true }
        frame = now
        for text in fading.allObjects where !text.layout.fadeOn(to: now) { fading.remove(text) }
        let passed = last == 0 ? Self.step : now - last
        let isBehind = isWriting && !pacer.isCaughtUp(with: reply.utf8)
        if isBehind, passed >= Self.step - 0.004 {
            last = now
            pacer.advance(in: reply.utf8, by: min(passed, 0.1))
            let words = Self.closing(reply[..<reply.utf8.index(reply.startIndex, offsetBy: pacer.shown)])
            // The first words take the place of what said the agent was thinking.
            withAnimation(shown.isEmpty && !words.isEmpty ? OrbitAskWorkTimelineView.motion : nil) {
                if words != shown { shown = words }
            }
        }
        guard !isBehind, !isGliding, fading.count == 0 else { return }
        if !isWriting { (turnID, shown) = (nil, "") }
        clock.invalidate()
        self.clock = nil
    }

    // MARK: - Actions - Markdown

    /// `text` without what makes no sense until more of it is there, and with open emphasis closed, so nothing shows as
    /// Markdown first and as itself after.
    static func closing(_ text: Substring) -> String {
        guard let part = OrbitAskMarkdown.parts(of: String(text)).last, !part.hasPrefix("```"), !part.hasPrefix("~~~"),
            part.contains(where: { "*`[$|".contains($0) })
        else { return String(text) }
        let before = String(text.dropLast(part.count))
        // An equation comes whole.
        let equations = part.components(separatedBy: "$$")
        if equations.count % 2 == 0 { return before + equations.dropLast().joined(separator: "$$") }
        var lines = part.split(separator: "\n", omittingEmptySubsequences: false)
        var line = lines.removeLast()
        let rows = lines.reversed().prefix { $0.hasPrefix("|") }.count
        // A table comes with its first row, and each row whole.
        if rows > 0 || line.hasPrefix("|") {
            if rows < 3 { lines.removeLast(rows) }
            return before + lines.map { $0 + "\n" }.joined()
        }
        let isInCode = line.components(separatedBy: "`").count % 2 == 0
        if !isInCode {
            // So do a link and a formula, unless they turn out to be neither.
            if let open = line.range(of: "[", options: .backwards)?.lowerBound, line[open...].count < 400,
                !line[open...].contains("]") || (line[open...].contains("](") && !line[open...].contains(")"))
            {
                line = line[..<open]
            }
            if line.components(separatedBy: "$").count % 2 == 0,
                let open = line.range(of: "$", options: .backwards)?.lowerBound, line[open...].count < 60,
                line[open...].dropFirst().first?.isNumber != true
            {
                line = line[..<open]
            }
        }
        let isBold = line.components(separatedBy: "**").count % 2 == 0
        while line.last?.isWhitespace == true || (isBold && line.hasSuffix("*")) { line = line.dropLast() }
        let isStillBold = line.components(separatedBy: "**").count % 2 == 0
        return before + lines.map { $0 + "\n" }.joined() + line + (isInCode ? "`" : isStillBold ? "**" : "")
    }
}

extension EnvironmentValues {
    /// The pace what is below comes in at, or nil for what is simply there.
    @Entry var orbitAskPace: OrbitAskPace?
}

/// Has what isn't text come in as softly as words do.
struct OrbitAskEaseIn: ViewModifier {
    @Environment(\.orbitAskPace) private var pace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isIn = false

    func body(content: Content) -> some View {
        content
            .opacity(isIn || pace == nil || reduceMotion ? 1 : 0)
            .onAppear { withAnimation(pace == nil ? nil : .easeOut(duration: OrbitAskPace.fade)) { isIn = true } }
    }
}
