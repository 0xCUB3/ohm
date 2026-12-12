import Foundation

/// An address on its way out of Ohm: to the pasteboard, a share sheet, or
/// anything else another app reads.
///
/// Only the core makes one, through `OhmKernel.linkToCopy(_:)`, and every
/// path that hands an address out takes one, so none can skip Super Copy:
/// while it is on, the address arrives unwrapped from a redirect and without
/// the parameters that track who followed it.
struct BrowserCopiedLink: Hashable, Sendable {
    // MARK: - Variables

    let url: URL?
    let markdown: String?

    // MARK: - Initializers

    fileprivate init(_ link: CopiedLink?) {
        url = link.flatMap { URL(string: $0.cleanedURL) }
        markdown = url == nil ? nil : link?.markdown
    }
}

extension OhmKernel {
    /// Prepares an address for URL-only callers.
    func linkToCopy(_ url: URL) -> BrowserCopiedLink {
        linkToCopy(url, title: nil)
    }

    /// Prepares both clipboard formats in the core. A failed preparation
    /// leaves the clipboard or share destination untouched.
    func linkToCopy(_ url: URL, title: String?) -> BrowserCopiedLink {
        BrowserCopiedLink(try? query(PreparedCopiedLink(url: url.absoluteString, title: title)))
    }
}
