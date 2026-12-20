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

    @MainActor
    func testMissingLinkCaptureRemovesWebKitCopyLinkItem() {
        let menu = NSMenu(title: "Context")
        let copyItem = NSMenuItem(title: "Copy Link", action: #selector(NSObject.description), keyEquivalent: "")
        copyItem.identifier = .copyLink
        let otherItem = NSMenuItem(title: "Reload", action: #selector(NSObject.description), keyEquivalent: "")
        menu.addItem(copyItem)
        menu.addItem(otherItem)

        let target = NSObject()
        let action = #selector(NSObject.description)
        BrowserDesktopWebView.configureCopyLinkItem(in: menu, linkURL: nil, target: target, action: action)
        XCTAssertFalse(menu.items.contains { $0.identifier == .copyLink })
        XCTAssertEqual(menu.items, [otherItem])

        let secondCopyItem = NSMenuItem(title: "Copy Link", action: nil, keyEquivalent: "")
        secondCopyItem.identifier = .copyLink
        menu.insertItem(secondCopyItem, at: 0)
        let capturedURL = URL(string: "https://example.com/?utm_source=test")!
        BrowserDesktopWebView.configureCopyLinkItem(in: menu, linkURL: capturedURL, target: target, action: action)
        XCTAssertEqual(secondCopyItem.target as? NSObject, target)
        XCTAssertEqual(secondCopyItem.action, action)
        XCTAssertEqual(secondCopyItem.representedObject as? URL, capturedURL)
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
