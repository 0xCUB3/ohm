import CoreGraphics
import Foundation

/// How a hand gets an action through to its app, and knows that it did.
///
/// Every action goes the least noticeable way first and is looked for on screen. An app may take one and leave it until
/// it next draws, which a covered window doesn't, so one that shows nothing there is looked for again in front before
/// anything is done twice. What the app needed is kept for as long as it runs.
extension ComputerHand {
    // MARK: - Types

    /// When the app does what it is asked while another app has the front.
    enum Behind {
        case unknown
        /// Even with its window covered.
        case acts
        /// Only while some of its window is in sight.
        case whenSeen
        case never
    }

    /// What an action is done through. An app that takes one kind may ignore another.
    enum Kind {
        case press, key, text, value
        /// A key with Command, which many apps take only in front.
        case shortcut
        /// A menu does what it says, so a choice that shows nothing isn't made again.
        case menu
    }

    /// One way to do an action.
    struct Way {
        let method: ComputerOutcome.Method
        /// Does it, and says whether the app took it.
        let act: () throws -> Bool
        /// Whether it takes the front, as the pointer does.
        var needsFront: Bool { method == .front }

        init(_ method: ComputerOutcome.Method, act: @escaping () throws -> Bool) {
            self.method = method
            self.act = act
        }
    }

    // MARK: - Actions

    /// Whoever asks for the front knows the app better, so it comes forward for every action from now on.
    public func worksOnlyInFront() { behind = .never }

    /// Does an action by the first of `ways` that `shows`, or by default changes anything the app says. Nil when the app
    /// took none. An action that was taken is done again only while `mayRepeat`, and never of a kind that has worked.
    func carryOut(
        _ kind: Kind, on element: Element?, _ ways: [Way], mayRepeat: () -> Bool = { true },
        shows: (() -> Bool)? = nil
    ) throws -> ComputerOutcome? {
        let before = look()
        let shows = shows ?? { self.look() != before }
        let isHidden = !screen.isInSight
        var taken: Way?
        return try inOneGo {
            /// Comes forward, and says whether what was taken before shows now.
            func showsInFront() throws -> Bool {
                guard try comeForward(for: element), taken != nil, waits(1.5, for: shows) else { return false }
                behind = isHidden ? .whenSeen : .never
                works[kind] = true
                return true
            }
            for way in ways where way.needsFront || works[kind] != false {
                if taken != nil, works[kind] == true || !mayRepeat() { break }
                if way.needsFront || behind == .never || isHidden && behind == .whenSeen, try showsInFront() {
                    return outcome(.front)
                }
                guard try way.act() else { continue }
                let wasTaken = taken != nil
                taken = way
                if waits(screen.isInFront ? 1.5 : 0.7, for: shows) {
                    // A kind that only the last resort does isn't tried another way again.
                    if !way.needsFront { works[kind] = true } else if wasTaken { works[kind] = false }
                    if isHidden, !hasComeForward { behind = .acts }
                    return outcome(hasComeForward ? .front : way.method)
                }
                guard isHidden, !hasComeForward, behind != .acts || works[kind] == true else { continue }
                // One that acts while covered is believed, once.
                if behind == .acts {
                    behind = .unknown
                    break
                }
                if try showsInFront() { return outcome(.front) }
            }
            // It may do even less than it did last time.
            if taken != nil, behind == .whenSeen, try showsInFront() { return outcome(.front) }
            guard let taken else { return nil }
            var outcome = outcome(hasComeForward ? .front : taken.method, note: nothingShown)
            outcome.ok = works[kind] == true
            return outcome
        }
    }

    /// Runs `work` and gives the front back after it, once for everything in it that came forward.
    func inOneGo<Result>(_ work: () throws -> Result) rethrows -> Result {
        depth += 1
        defer {
            depth -= 1
            if depth == 0, hasComeForward {
                // It shows what it did before it is covered again.
                screen.pause(0.1)
                if !screen.hasOpenedSomething { screen.stepBack() }
                hasComeForward = false
            }
        }
        return try work()
    }

    /// Brings the app to the front, and says whether it wasn't there.
    @discardableResult
    func comeForward(for element: Element?) throws -> Bool {
        guard !screen.isInFront else { return false }
        // One that comes late has the front to give back too.
        hasComeForward = true
        try screen.bringForward(for: element)
        return true
    }

    /// Whether `condition` holds within `seconds`, asking less often as time goes by.
    private func waits(_ seconds: Double, for condition: () -> Bool) -> Bool {
        var (left, pause) = (seconds, 0.02)
        while true {
            let began = ContinuousClock.now
            if condition() { return true }
            guard left > 0, !Task.isCancelled else { return false }
            screen.pause(pause)
            left -= max(pause, (ContinuousClock.now - began) / .seconds(1))
            pause = min(pause * 1.6, 0.2)
        }
    }

    /// All the app says of its windows now, as one number to compare. A password's value is never part of it.
    private func look() -> Int {
        var hasher = Hasher()
        let focused = screen.focused
        hasher.combine(focused)
        if let focused, !screen.isSecure(focused) { hasher.combine(screen.selectedRange(in: focused)) }
        let deadline = ContinuousClock.now + .seconds(0.6)
        var queue = (try? screen.roots()) ?? []
        hasher.combine(queue.count)
        var next = 0
        while next < queue.count, ContinuousClock.now < deadline {
            let element = queue[next]
            next += 1
            guard let reading = screen.read(element), reading.role != "AXMenuBar" else { continue }
            hasher.combine(reading.role)
            hasher.combine(reading.name)
            hasher.combine(reading.isEnabled)
            hasher.combine(reading.isOpen)
            hasher.combine(ComputerBounds(reading.frame ?? .zero))
            if !reading.isSecure, !Self.valueless.contains(reading.role) {
                hasher.combine(reading.value ?? screen.value(of: element))
            }
            queue += reading.children
        }
        return hasher.finalize()
    }

    private var nothingShown: String {
        "\(name) took it but shows no change\(hasComeForward ? ", in front too" : ""). Look with `screenshot` before you repeat it."
    }
}
