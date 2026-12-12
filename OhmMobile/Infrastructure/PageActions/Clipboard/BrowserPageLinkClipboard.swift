import UIKit

/// The pasteboard as the place a page's address goes. It takes only links
/// the core made, so everything it copies has been through Super Copy.
@MainActor
enum BrowserPageLinkClipboard {
    @discardableResult
    static func copy(_ links: [BrowserCopiedLink]) -> Bool {
        let addresses = links.compactMap(\.url?.absoluteString)
        guard !addresses.isEmpty, addresses.count == links.count else { return false }
        UIPasteboard.general.string = addresses.joined(separator: "\n")
        return true
    }

    @discardableResult
    static func copy(_ link: BrowserCopiedLink?) -> Bool {
        guard let url = link?.url else { return false }
        UIPasteboard.general.url = url
        return true
    }

    /// Copies `link` as prepared Markdown.
    @discardableResult
    static func copyMarkdown(_ link: BrowserCopiedLink?) -> Bool {
        guard let markdown = link?.markdown else { return false }
        UIPasteboard.general.string = markdown
        return true
    }
}
