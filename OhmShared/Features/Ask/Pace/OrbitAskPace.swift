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
    private static let glideFrameRate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    private static let writeFrameRate = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 15)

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
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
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

    /// Has the words `text` just got promote to full opacity after the fade hold without keeping the display link alive.
    func fadeIn(_ text: OrbitAskTextView) {
        fading.add(text)
        guard fadeTask == nil else { return }
        fadeTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { break }
                let now = CACurrentMediaTime()
                for view in self.fading.allObjects where !view.layout.fadeOn(to: now) { self.fading.remove(view) }
                if self.fading.count == 0 { break }
            }
            self?.fadeTask = nil
        }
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
        clock?.preferredFrameRateRange = isGliding ? Self.glideFrameRate : Self.writeFrameRate
        clock?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ clock: CADisplayLink) {
        let now = CACurrentMediaTime()
        if isGliding { isGliding = glides?(min(frame == 0 ? 1.0 / 60 : now - frame, 0.05)) == true }
        frame = now
        let rate = isGliding ? Self.glideFrameRate : Self.writeFrameRate
        if clock.preferredFrameRateRange != rate { clock.preferredFrameRateRange = rate }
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
        guard !isBehind, !isGliding else { return }
        if !isWriting { (turnID, shown) = (nil, "") }
        clock.invalidate()
        self.clock = nil
    }

    // MARK: - Actions - Markdown

    /// `text` without what makes no sense until more of it is there, and with open emphasis closed, so nothing shows as
    /// Markdown first and as itself after.
    static func closing(_ text: Substring) -> String {
        guard let part = OrbitAskMarkdown.lastPart(of: text), !part.hasPrefix("```"), !part.hasPrefix("~~~"),
            part.contains(where: { "*`[$|".contains($0) })
        else { return String(text) }
        let before = text[..<part.startIndex]
        // An equation comes whole.
        let equations = part.ranges(of: "$$")
        if !equations.count.isMultiple(of: 2), let last = equations.last {
            return String(before) + part[..<last.lowerBound]
        }
        var lines = part.split(separator: "\n", omittingEmptySubsequences: false)
        var line = lines.removeLast()
        let rows = lines.reversed().prefix { $0.hasPrefix("|") }.count
        // A table comes with its first row, and each row whole.
        if rows > 0 || line.hasPrefix("|") {
            if rows < 3 { lines.removeLast(rows) }
            return lines.isEmpty ? String(before) : String(before) + lines.joined(separator: "\n") + "\n"
        }
        let isInCode = !line.count(where: { $0 == "`" }).isMultiple(of: 2)
        if !isInCode {
            // So do a link and a formula, unless they turn out to be neither.
            if let open = line.range(of: "[", options: .backwards)?.lowerBound, line[open...].count < 400,
                !line[open...].contains("]") || (line[open...].contains("](") && !line[open...].contains(")"))
            {
                line = line[..<open]
            }
            if !line.count(where: { $0 == "$" }).isMultiple(of: 2),
                let open = line.range(of: "$", options: .backwards)?.lowerBound, line[open...].count < 60,
                line[open...].dropFirst().first?.isNumber != true
            {
                line = line[..<open]
            }
        }
        let isBold = !line.ranges(of: "**").count.isMultiple(of: 2)
        while line.last?.isWhitespace == true || (isBold && line.hasSuffix("*")) { line = line.dropLast() }
        let isStillBold = !line.ranges(of: "**").count.isMultiple(of: 2)
        let prefix = lines.isEmpty ? String(before) : String(before) + lines.joined(separator: "\n") + "\n"
        return prefix + line + (isInCode ? "`" : isStillBold ? "**" : "")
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
