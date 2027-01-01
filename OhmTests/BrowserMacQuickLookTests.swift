import AppKit
import QuickLookUI
import XCTest

@testable import Ohm

@MainActor
final class BrowserMacQuickLookTests: XCTestCase {
    func testPresentReclaimsPanelFromFocusedTextView() throws {
        let first = try makeImageFile(named: "first.png")
        let second = try makeImageFile(named: "second.png")
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let window = BrowserMacWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        window.contentView?.addSubview(textView)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        XCTAssertTrue(window.makeFirstResponder(textView))
        window.quickLook.present(second, in: [first, second], from: window)

        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertTrue(panel.dataSource === window.quickLook)
        XCTAssertEqual(panel.dataSource?.numberOfPreviewItems(in: panel), 2)
        XCTAssertEqual(panel.currentPreviewItemIndex, 1)
        XCTAssertEqual(panel.currentPreviewItem?.previewItemURL, second)
        XCTAssertFalse(window.firstResponder === textView)
    }

    func testDismissOnlyClosesMatchingOwnerTag() throws {
        let image = try makeImageFile(named: "tagged.png")
        defer { try? FileManager.default.removeItem(at: image) }
        let window = BrowserMacWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        window.quickLook.present(image, in: [image], from: window, tag: "download")
        window.quickLook.dismiss(tag: "other")

        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertEqual(window.quickLook.items, [image])
        XCTAssertTrue(panel.dataSource === window.quickLook)

        window.quickLook.dismiss(tag: "download")
        XCTAssertTrue(window.quickLook.items.isEmpty)
        XCTAssertNil(panel.dataSource)
    }

    func testRefreshFollowsItsOwnersFilesAndClosesWithNone() throws {
        let first = try makeImageFile(named: "first.png")
        let second = try makeImageFile(named: "second.png")
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let window = BrowserMacWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        window.quickLook.present(second, in: [first, second], from: window, tag: "draft")
        window.quickLook.refresh([], tag: "other")
        XCTAssertEqual(window.quickLook.items, [first, second])

        window.quickLook.refresh([second], tag: "draft")
        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertEqual(panel.dataSource?.numberOfPreviewItems(in: panel), 1)
        XCTAssertEqual(panel.currentPreviewItem?.previewItemURL, second)

        // A popover that takes the keys leaves the open panel without a data source.
        panel.dataSource = nil
        window.quickLook.refresh([], tag: "draft")
        XCTAssertTrue(window.quickLook.items.isEmpty)
        // The panel fades before it is gone.
        let closed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in MainActor.assumeIsolated { !panel.isVisible } }, object: nil)
        wait(for: [closed], timeout: 5)
    }

    func testAskTextViewsDoNotAcceptPreviewPanelControl() throws {
        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        let transcript = OrbitAskTextView(shape: .flow)
        let composer = OrbitAskComposerNSTextView()

        XCTAssertFalse(transcript.acceptsPreviewPanelControl(panel))
        XCTAssertFalse(composer.acceptsPreviewPanelControl(panel))
    }

    private func makeImageFile(named name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-ql-\(UUID().uuidString)-\(name)")
        let image = NSImage(size: NSSize(width: 16, height: 16))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)
        return url
    }
}
