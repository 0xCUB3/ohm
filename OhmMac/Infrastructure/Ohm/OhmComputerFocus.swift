import AppKit

/// The app to return to after a burst of foreground input. Each timer can consume only the return it scheduled.
struct OhmComputerFocus {
    // MARK: - Types

    struct Borrowed: Sendable {
        let previous: NSRunningApplication
        let target: NSRunningApplication
        let began: ContinuousClock.Instant
        let windows: Int
    }

    // MARK: - Variables

    private var pending: Borrowed?
    private var timer: UUID?
    var target: NSRunningApplication? { pending?.target }

    // MARK: - Actions

    mutating func schedule(_ focus: Borrowed) -> UUID {
        let id = UUID()
        pending = focus
        timer = id
        return id
    }

    mutating func take(for app: NSRunningApplication, id: UUID? = nil) -> Borrowed? {
        guard target == app, id == nil || id == timer else { return nil }
        defer { (pending, timer) = (nil, nil) }
        return pending
    }

    // gdp: law Keep user focus: result implies (sameTarget && quiet)
    // gdp: law Keep new dialogs open: result implies !opened
    // gdp: law Return borrowed focus: (sameTarget && quiet && !opened) implies result
    static func mayReturn(sameTarget: Bool, quiet: Bool, opened: Bool) -> Bool {
        return sameTarget && quiet && !opened
    }
}
