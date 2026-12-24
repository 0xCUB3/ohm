import AppKit
import OhmAgentRuntime
@preconcurrency import ScreenCaptureKit

/// Pictures of one window of another app, never of anything over it, with every password and card number covered.
///
/// Each is a picture of its own, taken only when someone looks.
struct OhmWindowPictures {
    // MARK: - Static Variables

    /// Enough for a card on any display, and little to draw.
    private static let cardSide: CGFloat = 420
    /// How long a window that showed no secret is taken to have none.
    private static let trust: Duration = .seconds(2)
    private static let queue = DispatchQueue(label: "app.ohm.window-pictures", qos: .utility)

    // MARK: - Variables

    private let window: OhmMacComputerWindow
    private let filter: SCContentFilter
    private let configuration = SCStreamConfiguration()
    /// Where the window's secrets last were, and when it said so.
    private var known: (places: [CGRect], at: ContinuousClock.Instant)?

    // MARK: - Initializers

    /// Pictures at most `side` pixels wide and high, for a card unless said.
    init(_ window: OhmMacComputerWindow, side: CGFloat = cardSide) async throws {
        self.window = window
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

    /// The window now, for a card that shows many. One found clean a moment ago isn't searched again, and the search
    /// after one picture is the one before the next.
    mutating func next() async throws -> CGImage? {
        if let known, known.places.isEmpty, known.at + Self.trust > .now { return try await capture() }
        let before = if let known { known.places } else { await secrets() }
        guard let before else { return nil }
        let image = try await capture()
        guard let after = await secrets() else {
            known = nil
            return nil
        }
        known = (after, .now)
        return Self.cover(before + after, on: image)
    }

    /// The window for an agent, or the part `region` of it, a place on screen, with the pixels to a point.
    func picture(of region: CGRect?) async throws -> (image: CGImage, scale: CGFloat)? {
        guard let before = await secrets() else { return nil }
        let whole = try await capture()
        guard let after = await secrets(), let image = Self.cover(before + after, on: whole) else { return nil }
        let scale = CGFloat(image.width) / max(window.bounds.width, 1)
        guard let region else { return (image, scale) }
        let part = region.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY)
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
            Self.queue.async {
                guard AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: window.pid) else {
                    return continuation.resume(returning: nil)
                }
                let screen = OhmMacComputerScreen(app)
                let bounds = window.boundsNow
                continuation.resume(
                    returning: screen.window(filling: bounds, title: window.title)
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
