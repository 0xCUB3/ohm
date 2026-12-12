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

    static let openedInBackgroundTab = BrowserNotice(
        message: String(localized: "Opened in Background Tab"),
        systemImage: "plus.square.on.square"
    )

    /// A download started in a window where its icon has nowhere to fly: the
    /// sidebar is hidden or Reduce Motion is on.
    static let downloadStarted = BrowserNotice(
        message: String(localized: "Download started"),
        systemImage: "arrow.down.circle"
    )

    /// The symbol a finished download is shown with, in the window's notice
    /// and in a Quick Window's download card.
    static let downloadFinishedSymbol = "checkmark.circle.fill"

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
            systemImage: downloadFinishedSymbol,
            action: open.map { BrowserNoticeAction(title: String(localized: "Open"), perform: $0) }
        )
    }

    /// What the window says once Clear archived a Space's open tabs, offering
    /// `undo`, which takes the clear back.
    static func tabsCleared(undo: @escaping @MainActor () -> Void) -> BrowserNotice {
        BrowserNotice(
            message: String(localized: "Tabs Cleared"),
            systemImage: "archivebox",
            action: BrowserNoticeAction(title: String(localized: "Undo"), perform: undo)
        )
    }

    /// What the window says once `count` passwords moved to the Space `spaceName`.
    static func passwordsMoved(count: Int, to spaceName: String) -> BrowserNotice {
        BrowserNotice(
            message: String(localized: "Moved \(count) passwords to \(spaceName)"),
            systemImage: "arrow.right.circle.fill"
        )
    }

    /// An extension handles passwords in the Space, so Ohm leaves them to it.
    static let passwordsLeftToExtension = BrowserNotice(
        message: String(localized: "Your password manager extension handles passwords here"),
        systemImage: "puzzlepiece.extension.fill")

    static let cardSaved = BrowserNotice(
        message: String(localized: "Card Saved"), systemImage: "checkmark.circle.fill")

    static let addressSaved = BrowserNotice(
        message: String(localized: "Address Saved"), systemImage: "checkmark.circle.fill")

    /// The page's zoom, as `label` names it.
    static func pageZoom(_ label: String) -> BrowserNotice {
        BrowserNotice(
            message: label, systemImage: "textformat.size",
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
}
