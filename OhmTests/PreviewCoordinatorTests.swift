import AppKit
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Synchronization
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class PreviewCoordinatorTests: XCTestCase {
    // MARK: - Actions - Scheduling

    func testFirstChangeFiresQuicklyAndRepeatedChangesThrottleToOnePerSecond() {
        let start = ContinuousClock.Instant.now
        let first = OhmPagePreviewCoordinator.nextCaptureDeadline(now: start, lastCapture: nil)
        XCTAssertEqual(start.duration(to: first), OhmPagePreviewCoordinator.firstChangeDelay)

        let rapid = OhmPagePreviewCoordinator.nextCaptureDeadline(
            now: start + .milliseconds(200), lastCapture: start)
        XCTAssertEqual(start.duration(to: rapid), OhmPagePreviewCoordinator.minimumCaptureInterval)

        let afterIdle = OhmPagePreviewCoordinator.nextCaptureDeadline(
            now: start + .seconds(2), lastCapture: start)
        XCTAssertEqual((start + .seconds(2)).duration(to: afterIdle), OhmPagePreviewCoordinator.firstChangeDelay)
    }

    // MARK: - Actions - Exact Fit

    func testExactPreviewFitCropsOrDownscalesWithoutUpscaling() throws {
        func makeImage(width: Int, height: Int) throws -> CGImage {
            let ctx = try XCTUnwrap(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return try XCTUnwrap(ctx.makeImage())
        }

        // Larger source downscales once to exact card dimensions.
        let big = try makeImage(width: 1280, height: 800)
        let fitted = try XCTUnwrap(OhmTakeoverCapture.exactPreviewFit(big, targetWidth: 512, targetHeight: 308))
        XCTAssertEqual(fitted.width, 512)
        XCTAssertEqual(fitted.height, 308)

        // Smaller source is never upscaled.
        let small = try makeImage(width: 300, height: 200)
        let kept = try XCTUnwrap(OhmTakeoverCapture.exactPreviewFit(small, targetWidth: 512, targetHeight: 308))
        XCTAssertEqual(kept.width, 300)
        XCTAssertEqual(kept.height, 200)
    }

    // MARK: - Actions - Unwatched, Still Pages & Content Dedup

    func testUnwatchedTakesNoPicturesAndStillHiddenPageNeverFlipsVisibility() async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-preview-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appending(path: "still.html")
        try """
        <!doctype html><html><body style="margin:0;background:#fff;color:#111;font:20px sans-serif">
        <h1>Still Card</h1>
        <script>
        window.__flips = 0;
        document.addEventListener('visibilitychange', () => { window.__flips++; });
        </script></body></html>
        """.write(to: file, atomically: true, encoding: .utf8)

        let tabID = try XCTUnwrap(app.browser.openNewTab(url: file, in: space.id, selecting: false))
        let tab = try XCTUnwrap(space.tabs.model(tabID))
        let page = try XCTUnwrap(app.pages.agentPage(for: tab, in: space))
        try await Task.sleep(for: .milliseconds(800))

        let coordinator = OhmPagePreviewCoordinator()
        // Rule 1: nobody watching -> dirty signal takes zero pictures.
        coordinator.markPageDirty(page.enginePage.id)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(coordinator.captureCount, 0)

        // Rule 2: watching a still hidden page captures once, never again, and flips visibility 0 times.
        let watchID = UUID()
        var delivered: [CGImage] = []
        coordinator.registerLocal(
            watchID: watchID, page: page, pixelWidth: 512, pixelHeight: 308, isAllowed: { true },
            deliver: { delivered.append($0) })
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.width, 512)
        XCTAssertEqual(delivered.first?.height, 308)

        let countAfterInitial = coordinator.captureCount
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(coordinator.captureCount, countAfterInitial)

        let flips = try await page.webKitView?.evaluateJavaScript("window.__flips || 0") as? Int
        let vis = try await page.webKitView?.evaluateJavaScript("document.visibilityState") as? String
        XCTAssertEqual(flips, 0)
        XCTAssertEqual(vis, "hidden")

        // Rule 5: identical dirty re-capture produces the same content key and sends 0 extra bytes.
        var emitted: [PreviewImageEvent] = []
        let chatID = UUID()
        let surfaceID = tabID
        coordinator.updateRemoteChat(
            peerFingerprint: "peer-a", sessionID: UUID(), chatID: chatID,
            entries: [PreviewWatchEntry(surfaceID: surfaceID, pixelWidth: 512, pixelHeight: 308)]
        ) { _ in
            (
                pageID: page.enginePage.id,
                target: .init(
                    source: .browserPage(page), validate: { true },
                    emit: { event in
                        emitted.append(event)
                        return true
                    })
            )
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(emitted.count, 1)
        let firstEvent = try XCTUnwrap(emitted.first)
        let firstKey = firstEvent.contentKey
        XCTAssertEqual(firstEvent.width, 512)
        XCTAssertEqual(firstEvent.height, 308)

        // Marking dirty when page didn't visually change never emits duplicate bytes.
        try await Task.sleep(for: .seconds(1.05))
        coordinator.markPageDirty(page.enginePage.id)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(emitted.count, 1)
        XCTAssertEqual(emitted.first?.contentKey, firstKey)

        // Heartbeat with matching knownKey does zero captures and sends zero bytes.
        let sessionID = UUID()
        var heartbeatEmitted: [PreviewImageEvent] = []
        let resolveHeartbeat: @MainActor (UUID) -> (pageID: UUID?, target: OhmPagePreviewCoordinator.RemoteTarget)? =
            { _ in
                (
                    pageID: page.enginePage.id,
                    target: .init(
                        source: .browserPage(page), validate: { true },
                        emit: { event in
                            heartbeatEmitted.append(event)
                            return true
                        })
                )
            }
        coordinator.updateRemoteChat(
            peerFingerprint: "peer-b", sessionID: sessionID, chatID: chatID,
            entries: [PreviewWatchEntry(surfaceID: surfaceID, pixelWidth: 512, pixelHeight: 308)],
            resolve: resolveHeartbeat)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(heartbeatEmitted.count, 1)
        let heartbeatKey = try XCTUnwrap(heartbeatEmitted.first?.contentKey)
        let countAfterHeartbeat = coordinator.captureCount

        try await Task.sleep(for: .seconds(1.05))
        coordinator.updateRemoteChat(
            peerFingerprint: "peer-b", sessionID: sessionID, chatID: chatID,
            entries: [
                PreviewWatchEntry(surfaceID: surfaceID, pixelWidth: 512, pixelHeight: 308, knownKey: heartbeatKey)
            ],
            resolve: resolveHeartbeat)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(coordinator.captureCount, countAfterHeartbeat)
        XCTAssertEqual(heartbeatEmitted.count, 1)

        // Heartbeat with nil knownKey retries and re-emits when the viewer still has no frame.
        coordinator.updateRemoteChat(
            peerFingerprint: "peer-b", sessionID: sessionID, chatID: chatID,
            entries: [PreviewWatchEntry(surfaceID: surfaceID, pixelWidth: 512, pixelHeight: 308, knownKey: nil)],
            resolve: resolveHeartbeat)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThan(coordinator.captureCount, countAfterHeartbeat)
        XCTAssertEqual(heartbeatEmitted.count, 2)

        // Unregistering stops further captures completely.
        coordinator.unregisterLocal(watchID: watchID)
        coordinator.clearAllRemote()
        let stoppedCount = coordinator.captureCount
        coordinator.markPageDirty(page.enginePage.id)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(coordinator.captureCount, stoppedCount)
    }

    // MARK: - Actions - Replaced Watches

    /// A watch asked for anew while a picture is taken never gets that picture, whether or not the one before may still
    /// show it. It gets the next, although nothing changed since.
    func testAWatchReplacedDuringItsCaptureGetsAPictureOfItsOwn() async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let file = FileManager.default.temporaryDirectory.appending(path: "ohm-preview-\(UUID().uuidString).html")
        try "<!doctype html><body style='background:#00f'>".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let tabID = try XCTUnwrap(app.browser.openNewTab(url: file, in: space.id, selecting: false))
        let page = try XCTUnwrap(app.pages.agentPage(for: try XCTUnwrap(space.tabs.model(tabID)), in: space))
        try await Task.sleep(for: .milliseconds(800))

        for (staysValid, color) in [(false, "#f00"), (true, "#0f0")] {
            let coordinator = OhmPagePreviewCoordinator()
            let (sessionID, chatID) = (UUID(), UUID())
            var sent: [(watch: String, capture: Int, key: String)] = []
            var (replaces, isReplaced) = (false, false)
            func watch(_ name: String, knownKey: String?, validate: @escaping @MainActor () async -> Bool) {
                coordinator.updateRemoteChat(
                    peerFingerprint: "peer", sessionID: sessionID, chatID: chatID,
                    entries: [.init(surfaceID: tabID, pixelWidth: 256, pixelHeight: 160, knownKey: knownKey)]
                ) { _ in
                    (
                        pageID: page.enginePage.id,
                        target: .init(
                            source: .browserPage(page), validate: validate,
                            emit: { event in
                                sent.append((name, coordinator.captureCount, event.contentKey))
                                return true
                            })
                    )
                }
            }
            watch("first", knownKey: nil) {
                if replaces {
                    replaces = false
                    // It runs once the capture under way first waits.
                    Task { @MainActor in
                        isReplaced = true
                        watch("second", knownKey: sent.first?.key) { true }
                    }
                }
                return staysValid || !isReplaced
            }
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(sent.map(\.watch), ["first"])

            _ = try await page.webKitView?.evaluateJavaScript("document.body.style.background = '\(color)'; 0")
            replaces = true
            coordinator.markPageDirty(page.enginePage.id)
            try await Task.sleep(for: .milliseconds(3_000))
            XCTAssertTrue(isReplaced)
            XCTAssertEqual(sent.map(\.watch), ["first", "second"])
            // The second capture was for the watch that is gone.
            XCTAssertEqual(sent.map(\.capture), [1, 3])
            XCTAssertNotEqual(sent.first?.key, sent.last?.key)
            coordinator.clearAllRemote()
        }
    }

    // MARK: - Actions - Live View

    func testALivePageShowsWhatItDrawsWithoutSayingSoAndCanBeWatchedAgain() async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let server = try await OhmHiddenCopyTests.Server(
            html: """
                <body style="margin:0"><canvas id="c" width="600" height="400"></canvas><script>
                let n = 0;
                window.draw = () => {
                  const g = document.getElementById('c').getContext('2d');
                  g.fillStyle = n++ % 2 ? '#c00' : '#00c'; g.fillRect(0, 0, 600, 400);
                };
                draw();
                </script></body>
                """)
        defer { server.listener.cancel() }
        let tabID = try XCTUnwrap(app.browser.openNewTab(url: server.url, in: space.id, selecting: false))
        let page = try XCTUnwrap(app.pages.agentPage(for: try XCTUnwrap(space.tabs.model(tabID)), in: space))
        try await Task.sleep(for: .milliseconds(600))
        // The second one finds the page watched before.
        for _ in 0..<2 {
            let frames = Mutex(0)
            let capture = OhmTakeoverCapture(
                source: .browserPage(page), maxWidth: 800, maxHeight: 600)
            capture.startFast(
                targetFPS: 60, hasCapacity: { true },
                onFrame: { _ in
                    frames.withLock { $0 += 1 }
                    return true
                })
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertLessThanOrEqual(frames.withLock { $0 }, 2, "A page that stands still settles after a paintover.")
            for _ in 0..<10 {
                _ = try await page.webKitView?.evaluateJavaScript("draw(); 0")
                try await Task.sleep(for: .milliseconds(150))
            }
            XCTAssertGreaterThan(frames.withLock { $0 }, 5, "A canvas says nothing of what it draws, and still shows.")
            capture.stop()
        }
    }

    // MARK: - Actions - Viewer Eviction & Wire Roundtrip

    func testViewerDropsPreviewWhenSurfaceDisappearsAndWireDecodesPreviewEvent() async throws {
        let chatID = UUID()
        let surfaceID = UUID()
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let image = try XCTUnwrap(ctx.makeImage())
        let payload = try XCTUnwrap(OhmTakeoverCapture.encodePreview(image, format: .jpeg))
        let event = PreviewImageEvent(
            chatID: chatID, surfaceID: surfaceID, contentKey: OhmPagePreviewCoordinator.contentKey(for: payload),
            format: .jpeg, width: 64, height: 64, payload: payload)

        let wire = try TakeoverWire.encodePreview(event)
        guard case .preview(let decoded) = TakeoverWire.decode(wire) else {
            return XCTFail("Expected preview stream event")
        }
        XCTAssertEqual(decoded, event)

        let controller = AskTakeoverController(bridge: OhmDeviceLinkBridge())
        let hostID = UUID()
        let threadID = UUID()
        controller.setPreviewInterest(
            for: surfaceID, in: threadID, hostDeviceID: hostID, remoteSessionID: chatID,
            pixelWidth: 64, pixelHeight: 64)
        await controller.applyPreviewEvent(decoded, on: hostID)
        XCTAssertNotNil(controller.previewSnapshot(for: surfaceID, in: threadID))

        controller.removePreviewInterest(for: surfaceID, in: threadID)
        XCTAssertNil(controller.previewSnapshot(for: surfaceID, in: threadID))
    }
}
