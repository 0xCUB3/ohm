import AppKit
import OhmAgentRuntime
@preconcurrency import ScreenCaptureKit
import Synchronization

/// Pictures of one window of another app, never of anything over it, with every password and card number covered.
///
/// Each is a picture of its own, taken only when someone looks.
struct OhmWindowPictures {
    // MARK: - Static Variables

    /// Enough for a card on any display, and little to draw.
    private static let cardSide: CGFloat = 420
    private static let queues = Mutex<[pid_t: DispatchQueue]>([:])

    static func queue(for pid: pid_t) -> DispatchQueue {
        queues.withLock { map in
            if let existing = map[pid] { return existing }
            let created = DispatchQueue(label: "app.ohm.window-pictures.\(pid)", qos: .utility)
            map[pid] = created
            return created
        }
    }

    static func removeQueue(for pid: pid_t) {
        queues.withLock { _ = $0.removeValue(forKey: pid) }
    }

    // MARK: - Variables

    private let window: OhmMacComputerWindow
    private let side: CGFloat
    private let bounds: CGRect
    private let filter: SCContentFilter
    private let configuration = SCStreamConfiguration()

    // MARK: - Initializers

    /// Pictures at most `side` pixels wide and high, for a card unless said.
    init(_ window: OhmMacComputerWindow, side: CGFloat = cardSide) async throws {
        self.window = window
        self.side = side
        bounds = window.boundsNow
        filter = try await Self.filter(of: window)
        let size = filter.contentRect.size
        let scale = min(CGFloat(filter.pointPixelScale), side / max(size.width, size.height, 1))
        configuration.width = max(1, Int(size.width * scale))
        configuration.height = max(1, Int(size.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
    }

    // MARK: - Actions

    /// What macOS calls `window` to picture or share it alone.
    static func filter(of window: OhmMacComputerWindow) async throws -> SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let shared = content.windows.first {
            $0.windowID == window.id && $0.owningApplication?.processID == window.pid
        }
        guard let shared else { throw BrowserBridgeError.scriptError("That window is gone.") }
        return SCContentFilter(desktopIndependentWindow: shared)
    }

    /// The window now, for a card that shows many. Always checks secrets before
    /// and after capture so a newly shown field is never transmitted unredacted.
    mutating func next() async throws -> CGImage? {
        if bounds != window.boundsNow { self = try await Self(window, side: side) }
        return try await picture(of: nil)?.image
    }

    /// The window for an agent, or the part `region` of it, a place on screen, with the pixels to a point.
    func picture(of region: CGRect?) async throws -> (image: CGImage, scale: CGFloat)? {
        guard bounds == window.boundsNow, let before = await secrets(), bounds == window.boundsNow else { return nil }
        let whole = try await capture()
        guard bounds == window.boundsNow, let after = await secrets(), bounds == window.boundsNow,
            let image = Self.cover(before + after, on: whole)
        else { return nil }
        let scale = CGFloat(image.width) / max(bounds.width, 1)
        guard let region else { return (image, scale) }
        let part = region.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        let pixels = CGRect(
            x: part.minX * scale, y: part.minY * scale, width: part.width * scale, height: part.height * scale)
        return image.cropping(to: pixels.integral).map { ($0, scale) }
    }

    private func capture() async throws -> CGImage {
        try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// Where the window shows a secret now, in parts of its size. The other app answers in its own time, so this waits
    /// on a queue.
    private func secrets() async -> [CGRect]? {
        await withCheckedContinuation { continuation in
            Self.queue(for: window.pid).async {
                guard AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: window.pid) else {
                    return continuation.resume(returning: nil)
                }
                let screen = OhmMacComputerScreen(app)
                guard bounds == window.boundsNow, bounds.width > 0, bounds.height > 0 else {
                    return continuation.resume(returning: nil)
                }
                continuation.resume(
                    returning: screen.window(id: window.id, filling: bounds, title: window.title)
                        .flatMap { screen.secretFrames(in: $0) }?
                        .map { frame in
                            CGRect(
                                x: (frame.minX - bounds.minX) / bounds.width,
                                y: (frame.minY - bounds.minY) / bounds.height,
                                width: frame.width / bounds.width, height: frame.height / bounds.height)
                        })
            }
        }
    }

    /// `image` with `places` of the window painted over, in a copy that keeps nothing of what was there.
    private static func cover(_ places: [CGRect], on image: CGImage) -> CGImage? {
        guard !places.isEmpty else { return image }
        let (width, height) = (CGFloat(image.width), CGFloat(image.height))
        guard
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor.gray.cgColor)
        for place in places {
            // Core Graphics measures from the bottom, the window from its top.
            context.fill(
                CGRect(
                    x: place.minX * width, y: (1 - place.maxY) * height, width: place.width * width,
                    height: place.height * height))
        }
        return context.makeImage()
    }
}
