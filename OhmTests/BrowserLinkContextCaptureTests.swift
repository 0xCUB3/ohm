import AppKit
import Foundation
import XCTest

@testable import Ohm

final class BrowserLinkContextCaptureTests: XCTestCase {
    func testOnlyWebSchemesAreCaptured() {
        let refused = [
            "javascript:alert(1)",
            "data:text/html,<b>hi</b>",
            "file:///etc/passwd",
            "mailto:someone@example.com",
            "about:blank",
            "ohm-extension-install://chrome-web-store/abc",
            "https:///no-host",
        ]
        for href in refused {
            var policy = BrowserLinkContextCapture()
            policy.record(body: makeBody(href: href))
            XCTAssertNil(
                policy.take()?.linkURL,
                "\(href) is not a destination the new-tab path would accept."
            )
        }
    }

    /// WebKit's own items hand out an address as it is, so none may stay without the page's report of what it is.
    @MainActor
    func testAddressItemsAreDroppedWithoutACapture() {
        let menu = makeMenu(
            .webKitCopyLink, .webKitCopyMediaLink, .webKitCopyLinkWithHighlight, .webKitShareMenu, .webKitCopyImage)
        XCTAssertEqual(configure(menu, for: nil), [])
        XCTAssertEqual(menu.items.map(\.identifier), [.webKitCopyImage])

        // Media that hasn't loaded has no Copy Link of its own, but WebKit still shares its address.
        let unloaded = makeMenu(.webKitShowHideMediaControls, .webKitShareMenu)
        XCTAssertEqual(configure(unloaded, for: nil), [])
        XCTAssertEqual(unloaded.items.map(\.identifier), [.webKitShowHideMediaControls])

        // An address only the page can read is no address to hand out either.
        let blob = makeMenu(.webKitCopyMediaLink, .webKitShareMenu)
        XCTAssertEqual(configure(blob, for: makeContext(source: "blob:https://example.com/1", media: .video)), [])
        XCTAssertEqual(blob.items, [])

        // WebKit still shares a link the page's report refused, such as `mailto:`.
        let refused = makeMenu(.webKitCopyLink, .webKitShareMenu)
        XCTAssertEqual(configure(refused, for: makeContext()), [])
        XCTAssertEqual(refused.items, [])
    }

    @MainActor
    func testAddressItemsHandTheCapturedAddressToOhm() throws {
        let link = "https://example.com/?utm_source=link"
        let source = "https://example.com/media?utm_source=media"

        let linkMenu = makeMenu(.webKitCopyLink, .webKitCopyLinkWithHighlight, .webKitShareMenu)
        let webKitShare = try XCTUnwrap(linkMenu.webKitItem(.webKitShareMenu))
        XCTAssertEqual(configure(linkMenu, for: makeContext(link: link)), [URL(string: link)])
        XCTAssertEqual(linkMenu.items.map(\.identifier), [.webKitCopyLink, .webKitShareMenu])
        XCTAssertFalse(linkMenu.items.contains(webKitShare))
        assertCopies(linkMenu.webKitItem(.webKitCopyLink), link)

        let mediaMenu = makeMenu(.webKitCopyMediaLink, .webKitShareMenu)
        XCTAssertEqual(configure(mediaMenu, for: makeContext(source: source, media: .video)), [URL(string: source)])
        assertCopies(mediaMenu.webKitItem(.webKitCopyMediaLink), source)

        let imageMenu = makeMenu(.webKitCopyImage)
        _ = configure(imageMenu, for: makeContext(source: source, media: .image))
        XCTAssertEqual(imageMenu.items.count, 2)
        assertCopies(imageMenu.items.last, source)
    }

    @MainActor
    func testTextAndImageSharesStayWebKits() {
        for context in [
            makeContext(selection: "Some text"), makeContext(source: "https://example.com/a.png", media: .image), nil,
        ] {
            let menu = makeMenu(.webKitShareMenu)
            let items = menu.items
            XCTAssertEqual(configure(menu, for: context), [])
            XCTAssertEqual(menu.items, items)
        }
    }

    @MainActor
    func testRewriteHTMLDoesNotMangleLongerPrefixMatchingURLs() {
        let raw = "https://example.com/?a=1"
        let clean = "https://example.com/"
        let longer = "https://example.com/?a=10"
        let longerWithParam = "https://example.com/?a=1&amp;b=2"
        let html =
            #"<a href="\#(raw)">\#(raw)</a> <a href='\#(longer)'>\#(longer)</a> <a href="\#(longerWithParam)">\#(longerWithParam)</a>"#

        let rewritten = BrowserDesktopWebView.rewriteHTML(html, replacements: [raw: clean])
        XCTAssertEqual(
            rewritten,
            #"<a href="\#(clean)">\#(clean)</a> <a href='\#(longer)'>\#(longer)</a> <a href="\#(longerWithParam)">\#(longerWithParam)</a>"#
        )
        XCTAssertFalse(
            BrowserDesktopWebView.htmlContainsExactURL(
                #"<a href="\#(longer)">\#(longer)</a>"#,
                urls: [raw]
            )
        )
        XCTAssertTrue(
            BrowserDesktopWebView.htmlContainsExactURL(
                #"<a href='\#(raw)'>Link</a>"#,
                urls: [raw]
            )
        )
    }

    // MARK: - Actions - Menus

    @MainActor
    private func makeMenu(_ identifiers: NSUserInterfaceItemIdentifier...) -> NSMenu {
        let menu = NSMenu()
        for identifier in identifiers {
            let item = NSMenuItem(title: identifier.rawValue, action: nil, keyEquivalent: "")
            item.identifier = identifier
            menu.addItem(item)
        }
        return menu
    }

    private func makeContext(
        link: String? = nil, source: String? = nil, media: BrowserContextMenuMediaType? = nil, selection: String? = nil
    ) -> BrowserDesktopWebViewMenuContext {
        BrowserDesktopWebViewMenuContext(
            linkURL: link.flatMap(URL.init(string:)), sourceURL: source.flatMap(URL.init(string:)), mediaType: media,
            selectionText: selection, isEditable: false)
    }

    /// Configures `menu` as the web view does, and answers the addresses Ohm was asked to share.
    @MainActor
    private func configure(_ menu: NSMenu, for context: BrowserDesktopWebViewMenuContext?) -> [URL] {
        var shared: [URL] = []
        BrowserDesktopWebView.configureAddressItems(
            in: menu, for: context, target: self, copy: #selector(NSObject.description),
            share: {
                shared.append($0)
                return NSMenuItem()
            })
        return shared
    }

    @MainActor
    private func assertCopies(_ item: NSMenuItem?, _ address: String, line: UInt = #line) {
        XCTAssertTrue(item?.target === self, line: line)
        XCTAssertEqual(item?.action, #selector(NSObject.description), line: line)
        XCTAssertEqual(item?.representedObject as? URL, URL(string: address), line: line)
    }

    private func makeBody(
        href: String? = nil,
        imageURL: String? = nil,
        selectionText: String? = nil,
        isEditable: Bool = false
    ) -> [String: Any] {
        var body: [String: Any] = [
            "version": BrowserLinkContextCapture.contractVersion,
            "token": 1,
            "editable": isEditable,
        ]
        body["href"] = href ?? NSNull()
        body["imageURL"] = imageURL ?? NSNull()
        body["selectionText"] = selectionText ?? NSNull()
        return body
    }
}
