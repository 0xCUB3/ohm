import Foundation

/// A transient message at the top of a browser window. It asks nothing of the
/// person: anything that needs a decision is a dialog, and everything else
/// that Ohm reports — a copy, a zoom change, an action that could not run —
/// is one of these. It may offer one action that undoes what it reports, such
/// as moving a page back to the engine it left.
struct BrowserNotice: Equatable, Hashable {
    // MARK: - Static Variables

    static let urlCopied = acknowledgement(.copiedURL)
    static let copied = acknowledgement(.copied)

    // MARK: - Variables

    let message: String
    let systemImage: String
    var action: BrowserNoticeAction?
    /// What VoiceOver reads when the words alone would leave out what they
    /// report, as a bare zoom percentage does; nil reads the message.
    var accessibilityLabel: String?

    /// Long enough to read: short confirmations leave quickly, sentences stay,
    /// and one that offers an action stays longest, so the person can take it.
    var duration: Duration {
        let base = Duration.seconds(2.0)
        let longest = Duration.seconds(4.5)
        guard action == nil else { return longest }
        let reading = Duration.milliseconds(message.count * 60)
        return min(max(base, reading), longest)
    }

    // MARK: - Actions - Notices

    private static func acknowledgement(_ notice: ToastNotice) -> BrowserNotice {
        BrowserNotice(message: String(localized: notice.text), systemImage: notice.symbol)
    }

    /// What the window says once `filename` has finished downloading, with
    /// an Open action where the platform has `open` for the file.
    static func downloadFinished(_ filename: String, open: (@MainActor () -> Void)? = nil) -> BrowserNotice {
        BrowserNotice(
            message: String(localized: "Downloaded \(filename)"),
            systemImage: "checkmark.circle.fill",
            action: open.map { BrowserNoticeAction(title: String(localized: "Open"), perform: $0) }
        )
    }

    /// Blank chats go away without a receipt. Undo applies only to this settlement in this Space.
    @MainActor
    static func settled(
        _ chat: BrowserAskThread, in ask: AskSessionStore, onUndo: @escaping @MainActor () -> Void = {}
    ) -> BrowserNotice? {
        guard let receipt = ask.threadMetadata(chat.id)?.settledAt else { return nil }
        let spaceID = ask.spaceID(of: chat)
        let undo = BrowserNoticeAction(title: String(localized: "Undo")) { [weak ask] in
            guard let ask, let current = ask.visibleThreadMetadata(chat.id), !current.isArchived,
                ask.spaceID(of: current) == spaceID, current.settledAt == receipt,
                ask.effectiveLifecycleState(of: current) == .settled
            else { return }
            ask.undoSettle(of: chat)
            onUndo()
        }
        return BrowserNotice(message: String(localized: "Settled"), systemImage: "checkmark.circle", action: undo)
    }

    /// What the window says once `clearing` archived a Space's tabs, offering
    /// `undo`, which takes it back.
    static func tabsCleared(_ clearing: BrowserTabsClearing, undo: @escaping @MainActor () -> Void) -> BrowserNotice {
        let message =
            if case .folder(_, let title) = clearing.scope {
                String(localized: "“\(title)” Deleted")
            } else {
                String(localized: "Tabs Cleared")
            }
        return BrowserNotice(
            message: message,
            systemImage: "archivebox",
            action: BrowserNoticeAction(title: String(localized: "Undo"), perform: undo)
        )
    }

    /// An extension handles passwords in the Space, so Ohm leaves them to it.
    static let passwordsLeftToExtension = BrowserNotice(
        message: String(localized: "Your password manager extension handles passwords here"),
        systemImage: "puzzlepiece.extension.fill")

    static func pageZoom(_ zoom: CGFloat, defaultZoom: CGFloat, reset: @escaping @MainActor () -> Void) -> BrowserNotice
    {
        let label = zoom.pageZoomPercentage
        return BrowserNotice(
            message: label, systemImage: "textformat.size",
            action: zoom.matchesPageZoom(defaultZoom)
                ? nil : BrowserNoticeAction(title: String(localized: "Reset"), perform: reset),
            accessibilityLabel: String(localized: "Page zoom \(label)"))
    }

    /// What the window says once clearing one site's `category` ended:
    /// cleared by every engine, or not.
    static func siteData(_ category: BrowsingDataCategory, cleared: Bool) -> BrowserNotice {
        let title = (cleared ? category.clearedTitle : category.failedTitle) ?? category.title
        return BrowserNotice(
            message: String(localized: title),
            systemImage: cleared ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
    }

    /// A page kept `shortcut`, and pressing it again runs `command`.
    static func pressAgain(_ shortcut: BrowserShortcut, for command: ShortcutCommand) -> BrowserNotice {
        let commandTitle = String(localized: command.title)
        return BrowserNotice(
            message: String(localized: "Press \(shortcut.displayString) Again to \(commandTitle)"),
            systemImage: "keyboard",
            accessibilityLabel: String(localized: "Press \(shortcut.displayString) again to \(commandTitle)"))
    }

    /// An action that could not run, with `reason` saying why.
    static func failure(_ reason: String) -> BrowserNotice {
        BrowserNotice(message: reason, systemImage: "exclamationmark.triangle.fill")
    }

    /// A transient note shown over the window (for example, a handoff or passkey refusal).
    static func info(_ message: String) -> BrowserNotice {
        BrowserNotice(message: message, systemImage: "person.fill")
    }
}
