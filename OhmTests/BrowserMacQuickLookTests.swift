import AppKit
import QuickLookUI
import XCTest

@testable import Ohm

@MainActor
final class BrowserMacQuickLookTests: XCTestCase {
    /// A view that takes the panel whenever the responder chain offers it.
    private final class PanelControllingView: NSView {
        override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
        override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {}
        override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
    }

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

    func testPresentLeavesFocusOnResponderWithoutPanelControl() throws {
        let image = try makeImageFile(named: "plain.png")
        defer { try? FileManager.default.removeItem(at: image) }
        let window = makeWindow()
        // Like a page's view, it has no `acceptsPreviewPanelControl(_:)`, which `NSObject` only declares.
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        window.contentView?.addSubview(page)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        XCTAssertTrue(window.makeFirstResponder(page))
        window.quickLook.present(image, from: window)

        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertTrue(panel.dataSource === window.quickLook)
        XCTAssertEqual(panel.currentPreviewItem?.previewItemURL, image)
        XCTAssertTrue(window.firstResponder === page)
    }

    func testPresentReclaimsPanelFromResponderAboveTheFocusedOne() throws {
        let image = try makeImageFile(named: "nested.png")
        defer { try? FileManager.default.removeItem(at: image) }
        let window = makeWindow()
        let container = PanelControllingView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        let focused = NSView(frame: container.bounds)
        container.addSubview(focused)
        window.contentView?.addSubview(container)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        XCTAssertTrue(window.makeFirstResponder(focused))
        window.quickLook.present(image, from: window)

        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertTrue(panel.dataSource === window.quickLook)
        XCTAssertEqual(panel.currentPreviewItem?.previewItemURL, image)
        XCTAssertTrue(window.firstResponder === window)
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
        let window = makeWindow()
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
        waitUntilClosed(panel)
    }

    func testOlderDraftLeavesAnotherWindowsPreviewOpen() throws {
        let draft = try makeImageFile(named: "draft.png")
        let download = try makeImageFile(named: "download.png")
        defer {
            try? FileManager.default.removeItem(at: draft)
            try? FileManager.default.removeItem(at: download)
        }
        // One that another test closed would take this one's preview along as it fades.
        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        waitUntilClosed(panel)
        let (older, newer) = (makeWindow(), makeWindow())
        older.makeKeyAndOrderFront(nil)
        newer.makeKeyAndOrderFront(nil)
        defer {
            older.close()
            newer.close()
        }

        older.quickLook.present(draft, from: older, tag: "draft")
        newer.quickLook.present(download, from: newer, tag: "download")
        // A popover that takes the keys leaves the open panel without a data source.
        panel.dataSource = nil
        older.quickLook.refresh([], tag: "draft")
        XCTAssertTrue(older.quickLook.items.isEmpty)
        // A closing panel fades, so give one the time to be gone.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(newer.quickLook.items, [download])

        newer.quickLook.dismiss(tag: "download")
        waitUntilClosed(panel)
    }

    func testAskTextViewsDoNotAcceptPreviewPanelControl() throws {
        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        let transcript = OrbitAskTextView(shape: .flow)
        let composer = OrbitAskComposerNSTextView()

        XCTAssertFalse(transcript.acceptsPreviewPanelControl(panel))
        XCTAssertFalse(composer.acceptsPreviewPanelControl(panel))
    }

    private func makeWindow() -> BrowserMacWindow {
        let window = BrowserMacWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    /// The panel fades before it is gone.
    private func waitUntilClosed(_ panel: QLPreviewPanel) {
        let closed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in MainActor.assumeIsolated { !panel.isVisible } }, object: nil)
        wait(for: [closed], timeout: 5)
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
