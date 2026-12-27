import CoreGraphics
import Foundation

/// How a hand gets an action through to its app, and knows that it did.
///
/// A covered app can draw late. Wait for its answer without simulating activation, and check again before
/// repeating an action in front. One control's refusal never forces other controls to come forward.
extension ComputerHand {
    // MARK: - Types

    /// How the app stands while it works, from the least to the most noticeable.
    enum Stance: Int, Comparable {
        /// As it is, behind other apps.
        case behind
        case front

        static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
    }

    /// What an action is done through. An app that takes one kind may ignore another.
    enum Kind {
        case press, key, text, value, drag
        /// A key with Command, which most apps take only when active.
        case shortcut
        /// A menu does what it says, so a choice that shows nothing isn't made again.
        case menu
    }

    /// A way to do a kind of action, which works in an app or doesn't.
    struct Skill: Hashable {
        let kind: Kind
        let method: ComputerOutcome.Method
        let stance: Stance
    }

    /// All an app said at one time, to tell whether it changed.
    struct Look {
        /// What each control says. A large app isn't read to its end.
        var controls: [Int] = []
        var isWhole = false
        var focused: Element?
        var selection: NSRange?

        func isSaid(in other: Look) -> Bool {
            zip(controls, other.controls).allSatisfy(==)
                && (!isWhole || !other.isWhole || controls.count == other.controls.count)
        }

        /// Regaining the keyboard alone is no sign that `element` was worked.
        func shows(since other: Look, on element: Element?) -> Bool {
            guard isSaid(in: other) else { return true }
            guard let focused else { return false }
            guard let earlier = other.focused else { return focused == element }
            return focused != earlier || selection != other.selection
        }
    }

    /// One way to do an action, and how the app must stand for it.
    struct Way {
        let method: ComputerOutcome.Method
        let stance: Stance
        /// Does it, and says whether the app took it.
        let act: () throws -> Bool

        init(_ method: ComputerOutcome.Method, _ stance: Stance = .behind, act: @escaping () throws -> Bool) {
            (self.method, self.stance, self.act) = (method, stance, act)
        }
    }

    // MARK: - Actions

    /// An explicit foreground request belongs only to the current command, including its nested actions.
    public func withFrontRequested<Result>(_ requested: Bool, work: () throws -> Result) throws -> Result {
        guard requested else { return try work() }
        let prior = explicitFront
        explicitFront = true
        defer { explicitFront = prior }
        return try inOneGo {
            try comeForward(for: nil)
            return try work()
        }
    }

    func carryOut(
        _ kind: Kind, on element: Element?, _ ways: [Way], mayRepeat: () -> Bool = { true },
        shows: (() -> Bool)? = nil, isSo: @escaping () -> Bool = { false }
    ) throws -> ComputerOutcome? {
        var before = look()
        let trusts = shows == nil
        let shows = shows ?? { isSo() || self.look().shows(since: before, on: element) }
        let inSight = screen.isInFront || screen.isInSight
        var taken: Skill?
        var isKnown: Bool {
            guard kind != .menu else { return true }
            guard trusts, let taken, let minimum = works[taken] else { return false }
            return minimum <= standing
        }
        func isShown(within time: Double) -> Bool {
            guard let taken, waits(time, for: shows) else { return false }
            works[taken] = min(works[taken] ?? .front, standing)
            return true
        }
        defer { if kind == .menu || kind == .shortcut { opened = .now } }
        return try inOneGo {
            for way in ways {
                if let taken {
                    if kind == .press, let element, screen.read(element) == nil { return outcome(taken.method) }
                    if isKnown || !mayRepeat() { break }
                }
                let mayComeForward = allowsAutoForeground || explicitFront
                if !mayComeForward, standing < .front, way.stance == .front { continue }
                // A completely covered app may not draw until it comes forward. Check before repeating there.
                if mayComeForward, standing < .front, way.stance == .front || (taken != nil && !inSight) {
                    try comeForward(for: element)
                    if let taken {
                        if isShown(within: 1.5) { return outcome(taken.method) }
                    } else {
                        before = look()
                    }
                }
                guard try way.act() else { continue }
                taken = Skill(kind: kind, method: way.method, stance: way.stance)
                if isShown(within: inSight ? 0.7 : 1.4) { return outcome(way.method) }
            }
            guard let taken else { return nil }
            var outcome = outcome(taken.method, note: nothingShown)
            // Posting a CGEvent offers no acknowledgment, even if the same route worked last time.
            outcome.ok = isKnown && (taken.method == .accessibility || taken.method == .menu)
            return outcome
        }
    }

    /// Only the outermost action gives the foreground back.
    func inOneGo<Result>(_ work: () throws -> Result) rethrows -> Result {
        depth += 1
        defer {
            depth -= 1
            if depth == 0, stance == .front {
                if !screen.hasOpenedSomething { screen.stepBack() }
                stance = .behind
            }
        }
        return try work()
    }

    var standing: Stance { screen.isInFront ? .front : stance }

    private func comeForward(for element: Element?) throws {
        try screen.bringForward(for: element)
        stance = .front
    }

    /// Waits a moment until the app says the same twice, the keyboard's place included.
    func settle() {
        var last = look()
        for _ in 0..<10 {
            screen.pause(0.04)
            let now = look()
            if now.isSaid(in: last), now.focused == last.focused { return }
            last = now
        }
    }

    private func waits(_ time: Double, for condition: () -> Bool) -> Bool {
        var (left, pause) = (time, 0.02)
        while true {
            let began = ContinuousClock.now
            if condition() { return true }
            guard left > 0, !Task.isCancelled else { return false }
            screen.pause(pause)
            left -= max(pause, (ContinuousClock.now - began) / .seconds(1))
            pause = min(pause * 1.6, 0.2)
        }
    }

    /// What the app says of its windows now, to compare. A password's value is never part of it.
    private func look() -> Look {
        var look = Look()
        look.focused = screen.focused.flatMap { screen.read($0)?.role == "AXWindow" ? nil : $0 }
        look.selection = look.focused.flatMap { screen.isSecure($0) ? nil : screen.selectedRange(in: $0) }
        let deadline = ContinuousClock.now + .seconds(0.6)
        var queue = (try? screen.roots()) ?? []
        var next = 0
        while next < queue.count, ContinuousClock.now < deadline {
            let element = queue[next]
            next += 1
            guard let reading = screen.read(element), reading.role != "AXMenuBar" else { continue }
            queue += reading.children
            // A window's frame gains one of these as it becomes active.
            if reading.name == nil, ["AXGroup", "AXUnknown"].contains(reading.role) { continue }
            var hasher = Hasher()
            hasher.combine(reading.role)
            hasher.combine(reading.name)
            hasher.combine(reading.isEnabled)
            hasher.combine(reading.isOpen)
            hasher.combine(ComputerBounds(reading.frame ?? .zero))
            if !reading.isSecure, !Self.valueless.contains(reading.role) {
                hasher.combine(reading.value ?? screen.value(of: element))
            }
            look.controls.append(hasher.finalize())
        }
        look.isWhole = next == queue.count
        return look
    }

    private var nothingShown: String {
        "\(name) shows no change\(stance == .front ? ", in front too" : ""). See what changed, or `read` it, before you repeat it."
    }
}
