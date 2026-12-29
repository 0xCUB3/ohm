import AppKit

extension NSUserInterfaceItemIdentifier {
    // MARK: - Static Variables

    /// WebKit's own context menu items, found by identifier rather than by
    /// their localized titles.
    static let webKitSearchWeb = Self("WKMenuItemIdentifierSearchWeb")
    static let webKitOpenLinkInNewWindow = Self("WKMenuItemIdentifierOpenLinkInNewWindow")
    static let webKitOpenImageInNewWindow = Self("WKMenuItemIdentifierOpenImageInNewWindow")
    static let webKitOpenMediaInNewWindow = Self("WKMenuItemIdentifierOpenMediaInNewWindow")
    static let webKitOpenFrameInNewWindow = Self("WKMenuItemIdentifierOpenFrameInNewWindow")
    static let webKitPaste = Self("WKMenuItemIdentifierPaste")
    static let webKitDownloadImage = Self("WKMenuItemIdentifierDownloadImage")
    static let webKitCopyImage = Self("WKMenuItemIdentifierCopyImage")
    static let webKitCopyLink = Self("WKMenuItemIdentifierCopyLink")
    static let webKitCopyMediaLink = Self("WKMenuItemIdentifierCopyMediaLink")
    static let webKitCopyLinkWithHighlight = Self("WKMenuItemIdentifierCopyLinkWithHighlight")
    static let webKitShowHideMediaControls = Self("WKMenuItemIdentifierShowHideMediaControls")
    static let webKitShareMenu = Self("WKMenuItemIdentifierShareMenu")
}
