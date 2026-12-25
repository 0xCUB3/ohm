import CoreGraphics
import Foundation

/// How a hand gets an action through to its app, and knows that it did.
///
/// Every action goes the least noticeable way first and is looked for in what the app says. A covered app may do a thing
/// and not say so until it next draws, or need to believe that it is active. So one that shows nothing is looked for
/// again with the app awake, and only then in front, before anything is done twice. What the app needed is kept for as
/// long as it runs.
extension ComputerHand {
    // MARK: - Types

    /// How the app stands while it works, from the least to the most noticeable.
    enum Stance: Int, Comparable {
        /// As it is, behind other apps.
        case behind
        /// Told that it is active, so it draws and takes shortcuts, while the person's app keeps the front.
        case awake
        case front

        static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
    }

    /// What an action is done through. An app that takes one kind may ignore another.
    enum Kind: CaseIterable {
        case press, key, text, value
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

        /// Being woken gives the app its keyboard back, which is no sign that `element` was worked.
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

    /// Whoever asks for the front knows the app better, so it comes forward for every action from now on.
    public func worksOnlyInFront() {
        for kind in Kind.allCases { needed[kind] = .front }
    }

    /// Has a covered app that may draw only when awake say how things are now, before anyone reads or pictures it.
    public func refresh() {
        guard !screen.isInFront, stance == .behind, drawsOnlyAwake != false, !screen.isInSight else { return }
        let before = drawsOnlyAwake == nil ? look() : nil
        // One that was never active may draw only the second time it is.
        for _ in 0..<2 {
            screen.wake()
            screen.pause(0.06)
            screen.rest()
            guard let before else { return }
            if !look().isSaid(in: before) {
                drawsOnlyAwake = true
                return
            }
            screen.pause(0.04)
        }
    }

    /// Does an action by the first of `ways` that `shows`, or by default changes anything the app says. Nil when the app
    /// took none. One that was taken is done again only while `mayRepeat`, never when the way it went is known to work,
    /// and never before the app was seen to show what it does. Whoever says what `shows` is sure, so there nothing is
    /// taken on trust. When it `isSo` already, no change is needed.
    func carryOut(
        _ kind: Kind, on element: Element?, _ ways: [Way], mayRepeat: () -> Bool = { true },
        shows: (() -> Bool)? = nil, isSo: @escaping () -> Bool = { false }
    ) throws -> ComputerOutcome? {
        // What it had yet to say isn't an answer to this. It rests again, as a popover this opens would close with that.
        if drawsOnlyAwake == nil { refresh() }
        var before = look()
        let isInSight = screen.isInFront || screen.isInSight
        let trusts = shows == nil
        let shows = shows ?? { isSo() || self.look().shows(since: before, on: element) }
        var taken: Way?
        var tried: [Skill] = []
        var stood = Stance.behind
        func skill(_ way: Way) -> Skill { Skill(kind: kind, method: way.method, stance: way.stance) }
        var isKnown: Bool {
            kind == .menu || trusts && taken.flatMap { works[skill($0)] }.map { $0 <= standing } ?? false
        }
        /// Looks for what was taken, and learns from it when it shows.
        func isShown(within time: Double = 0.7) -> Bool {
            guard let taken else { return false }
            let (isShown, wasTold) = waits(time, for: shows)
            guard isShown else { return false }
            works[skill(taken)] = min(works[skill(taken)] ?? .front, standing)
            // macOS itself says where the keyboard is, so that is no sign that the app draws.
            if !isInSight, standing < .front, drawsOnlyAwake != true, !look().isSaid(in: before) {
                drawsOnlyAwake = wasTold || standing > stood
            }
            return true
        }
        /// Stands as `wanted`, one step at a time, and says whether what was taken before shows on the way.
        func isShown(standing wanted: Stance) throws -> Bool {
            while standing < wanted, let next = Stance(rawValue: stance.rawValue + 1) {
                try stand(next, for: element)
                // It may say now what it did long before.
                if taken == nil { before = look() }
                // One in front may be slow to come up.
                guard isShown(within: next == .front ? 1.5 : 0.7) else { continue }
                if next == .front { needed[kind] = .front }
                return true
            }
            return false
        }
        /// Whether what the app does would show by now without the front.
        var isTelling: Bool { isInSight || drawsOnlyAwake != nil }
        defer { if kind == .menu || kind == .shortcut { opened = .now } }
        return try inOneGo {
            let least = max(!isInSight && drawsOnlyAwake == true ? .awake : .behind, needed[kind] ?? .behind)
            for way in ways where !isVain.contains(skill(way)) {
                if let taken {
                    // A control that is gone did what it does, as a folder that opened.
                    if kind == .press, let element, screen.read(element) == nil { return outcome(taken.method) }
                    if isKnown || !mayRepeat() { break }
                    if !isTelling, try isShown(standing: .front) { return outcome(taken.method) }
                }
                if try isShown(standing: max(way.stance, least)) { return outcome(taken?.method ?? way.method) }
                guard try way.act() else { continue }
                defer { tried.append(skill(way)) }
                (taken, stood) = (way, standing)
                if isShown() {
                    // What the app only seemed to take isn't tried again.
                    isVain.formUnion(tried)
                    return outcome(way.method)
                }
                if try isShown(standing: .awake) { return outcome(way.method) }
            }
            guard let taken else { return nil }
            if kind != .menu, !isTelling, try isShown(standing: .front) { return outcome(taken.method) }
            var outcome = outcome(taken.method, note: nothingShown)
            outcome.ok = isKnown
            return outcome
        }
    }

    /// Runs `work`, and once for everything in it lets the app be as it was: asleep, or behind the person's again.
    func inOneGo<Result>(_ work: () throws -> Result) rethrows -> Result {
        depth += 1
        defer {
            depth -= 1
            if depth == 0 {
                switch stance {
                case .behind: break
                case .awake: screen.rest()
                case .front:
                    // It shows what it did before it is covered again.
                    screen.pause(0.1)
                    if !screen.hasOpenedSomething { screen.stepBack() }
                }
                stance = .behind
            }
        }
        return try work()
    }

    /// How the app stands now, whoever brought it forward.
    var standing: Stance { screen.isInFront ? .front : stance }

    private func stand(_ stance: Stance, for element: Element?) throws {
        // One that comes forward late has the front to give back too.
        self.stance = stance
        if stance == .awake { screen.wake() } else { try screen.bringForward(for: element) }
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

    /// Whether `condition` holds within `time`, asking less often as it goes by, and whether the app was told to draw
    /// for it.
    private func waits(_ time: Double, for condition: () -> Bool) -> (holds: Bool, wasTold: Bool) {
        var (left, pause, looks) = (time, 0.02, 0)
        while true {
            let began = ContinuousClock.now
            if condition() { return (true, looks >= 3 && stance == .awake) }
            guard left > 0, !Task.isCancelled else { return (false, false) }
            screen.pause(pause)
            looks += 1
            // An app that is only told it is active draws once each time it is.
            if stance == .awake, looks == 3 || looks == 6 {
                screen.rest()
                // macOS drops the one when the other comes right after it.
                screen.pause(0.04)
                screen.wake()
            }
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
        "\(name) took it but shows no change\(stance == .front ? ", in front too" : ""). See what changed, or `read` it, before you repeat it."
    }
}
