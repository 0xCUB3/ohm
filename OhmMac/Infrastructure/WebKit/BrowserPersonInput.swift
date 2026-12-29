import AppKit

/// The last click or key press a person made in a page. WebKit reports no keys or button for a window a script
/// opens, and nothing says whether an agent or the person asked for one, so the input the page is answering does.
struct BrowserPersonInput {
    // MARK: - Static Variables

    /// How long WebKit lets a page's timers act on a person's input.
    private static let lifetime: TimeInterval = 1

    // MARK: - Variables

    private let timestamp: TimeInterval
    /// The keys held for a click. A key press names none, since its own keys are a shortcut rather than a gesture on
    /// a link.
    private let modifiers: ShortcutModifiers
    private let middleClick: Bool

    /// Whether the page may still be answering the input.
    var isRecent: Bool { ProcessInfo.processInfo.systemUptime - timestamp <= Self.lifetime }

    // MARK: - Initializers

    /// Nil for an event an agent hands the page itself, which the app never took from its queue.
    @MainActor
    init?(_ event: NSEvent) {
        guard NSApp.currentEvent === event else { return nil }
        timestamp = event.timestamp
        modifiers = event.type == .keyDown ? [] : ShortcutModifiers(event.modifierFlags)
        middleClick = event.type == .otherMouseUp && event.buttonNumber == 2
    }

    // MARK: - Actions - Links

    /// The gesture behind a new window: `reported`, or this input's where WebKit reported no key or button.
    func gesture(for reported: LinkGesture) -> LinkGesture {
        guard reported.modifiers.isEmpty, !reported.middleClick else { return reported }
        return LinkGesture(
            userActivated: reported.userActivated, topLevel: reported.topLevel, modifiers: modifiers,
            middleClick: middleClick)
    }
}
