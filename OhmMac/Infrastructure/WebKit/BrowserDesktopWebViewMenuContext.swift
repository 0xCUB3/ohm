import AppKit
import Foundation

/// The content the right-click that is opening WebKit's own web-content
/// context menu landed on.
struct BrowserDesktopWebViewMenuContext: Equatable, Sendable {
    // MARK: - Variables

    let linkURL: URL?
    /// The address of the image, video or audio, which can be one only the page can read, such as a `blob:`.
    let sourceURL: URL?
    let mediaType: BrowserContextMenuMediaType?
    let selectionText: String?
    /// Whether the right-click landed in editable content.
    let isEditable: Bool

    var imageDownloadURL: URL? { mediaType == .image ? sourceURL : nil }
    /// The image's address on the web, which another app can open.
    var imageLinkURL: URL? { mediaType == .image ? webSourceURL : nil }
    /// The video's or audio's address on the web, which another app can open.
    var mediaLinkURL: URL? { mediaType == .image ? nil : webSourceURL }

    private var webSourceURL: URL? { sourceURL.flatMap { ExternalWebLink.accepts($0) ? $0 : nil } }
}
