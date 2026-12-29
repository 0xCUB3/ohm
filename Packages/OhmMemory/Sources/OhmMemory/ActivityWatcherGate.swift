import Foundation

/// Privacy and lifecycle decision gate for Ohm's opt-in Context Awareness.
///
/// Defaults to disabled (`enabled == false`). Captures are refused whenever the watcher is off or paused, the
/// screen is locked or asleep, a Private or Locked Space is active, secure input is enabled, or the frontmost
/// app/domain is excluded. Queries from a Private Space never open the activity store and return nothing.
public struct ActivityWatcherGate: Sendable, Equatable {
    // MARK: - Variables

    public private(set) var enabled = false
    public private(set) var paused = false
    public private(set) var screenLocked = false
    public private(set) var screenAsleep = false
    public private(set) var isPrivateSpace = false
    public private(set) var isLockedSpace = false
    public private(set) var secureInputActive = false
    public private(set) var screenTextEnabled = false
    public private(set) var screenRecordingGranted = false
    public private(set) var accessibilityGranted = false
    public private(set) var lastExcluded = false
    public private(set) var lastCaptureAllowed = false
    public private(set) var lastScreenTextAllowed = false
    public private(set) var lastAccessibilityTextAllowed = false
    public private(set) var queryIsPrivateSpace = false
    public private(set) var lastQueryAllowed = false
    public private(set) var storeOpened = false

    // MARK: - Initializers

    public init() {}

    // gdp: law Disabled watcher never captures: !enabled implies !lastCaptureAllowed
    // gdp: law Paused watcher never captures: paused implies !lastCaptureAllowed
    // gdp: law Locked or asleep screen never captures: (screenLocked || screenAsleep) implies !lastCaptureAllowed
    // gdp: law Private or locked Space never captures: (isPrivateSpace || isLockedSpace) implies !lastCaptureAllowed
    // gdp: law Secure input never captures: secureInputActive implies !lastCaptureAllowed
    // gdp: law Excluded app or domain never captures: lastExcluded implies !lastCaptureAllowed
    // gdp: law Screen text requires capture and granted permission: lastScreenTextAllowed implies (lastCaptureAllowed && screenTextEnabled && screenRecordingGranted)
    // gdp: law Accessibility text requires capture and granted permission: lastAccessibilityTextAllowed implies (lastCaptureAllowed && screenTextEnabled && accessibilityGranted)
    // gdp: law Private Space query never reads activity: queryIsPrivateSpace implies (!lastQueryAllowed && !storeOpened)

    // MARK: - Actions - Gate

    // Granting methods come first: gdp-wired's Swift reader is order-sensitive (see MemoryDeliveryGate).

    /// Evaluates whether one frontmost-window observation may be captured right now, and whether its text may be
    /// read through Accessibility, and through on-device recognition of the screen.
    public mutating func evaluateCapture(
        secureInputActive secureInput: Bool,
        excluded: Bool,
        screenRecordingGranted recordingGranted: Bool,
        accessibilityGranted accessGranted: Bool
    ) -> Bool {
        secureInputActive = secureInput
        lastExcluded = excluded
        screenRecordingGranted = recordingGranted
        accessibilityGranted = accessGranted
        lastCaptureAllowed = false
        lastScreenTextAllowed = false
        lastAccessibilityTextAllowed = false
        if !enabled || paused || screenLocked || screenAsleep || isPrivateSpace || isLockedSpace
            || secureInput || excluded
        {
            return false
        }
        lastCaptureAllowed = true
        if screenTextEnabled && recordingGranted {
            lastScreenTextAllowed = true
        }
        if screenTextEnabled && accessGranted {
            lastAccessibilityTextAllowed = true
        }
        return true
    }

    /// Evaluates whether an activity query may open and read the activity store.
    /// Hard law: a Private Space query never opens the store and always returns `false`.
    public mutating func evaluateQuery(isPrivateSpace privateQuery: Bool) -> Bool {
        queryIsPrivateSpace = privateQuery
        lastQueryAllowed = false
        if privateQuery {
            storeOpened = false
            return false
        }
        lastQueryAllowed = true
        storeOpened = true
        return true
    }

    /// Updates capture configuration (`enabled`, `paused`, and optional `screenTextEnabled`).
    /// Clears prior capture decisions until re-evaluated.
    public mutating func configure(
        enabled nextEnabled: Bool,
        paused nextPaused: Bool,
        screenTextEnabled nextScreenText: Bool
    ) {
        enabled = nextEnabled
        paused = nextPaused
        screenTextEnabled = nextScreenText
        lastCaptureAllowed = false
        lastScreenTextAllowed = false
        lastAccessibilityTextAllowed = false
    }

    /// Updates screen lock/sleep state and active browser Space privacy/lock state.
    public mutating func updateEnvironment(
        screenLocked nextLocked: Bool,
        screenAsleep nextAsleep: Bool,
        isPrivateSpace nextPrivateSpace: Bool,
        isLockedSpace nextLockedSpace: Bool
    ) {
        screenLocked = nextLocked
        screenAsleep = nextAsleep
        isPrivateSpace = nextPrivateSpace
        isLockedSpace = nextLockedSpace
        lastCaptureAllowed = false
        lastScreenTextAllowed = false
        lastAccessibilityTextAllowed = false
    }

    /// Records that the activity SQLite store was closed (for example under memory pressure).
    public mutating func closeStore() {
        storeOpened = false
        lastQueryAllowed = false
    }
}
