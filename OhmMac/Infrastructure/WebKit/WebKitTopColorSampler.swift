import AppKit
import Combine
import WebKit

/// Reads the color along the top of a page as it is drawn, whatever draws it,
/// so a compact toolbar can blend into it. A site shows its last color as
/// soon as its page arrives, and the first paint corrects it.
@MainActor
final class WebKitTopColorSampler {
    // MARK: - Static Variables

    /// How many places across the page are compared.
    private static let samples = 16
    /// How much a channel may differ between them, of 255, and still count as one color.
    private static let tolerance = 10
    /// A page settles this long after it finishes loading or moves within itself.
    private static let settling: Duration = .milliseconds(250)
    private static let maximumSites = 200
    /// The last color of each site a page of this launch showed. Never saved.
    private static var colors: [String: NSColor] = [:]

    // MARK: - Variables

    private weak var webView: WKWebView?
    private let receive: @MainActor (NSColor?) -> Void
    private var changes: AnyCancellable?
    private var sampling: Task<Void, Never>?
    /// Private pages leave no color behind.
    private var remembers: Bool { webView?.configuration.websiteDataStore.isPersistent == true }

    // MARK: - Initializers

    init(_ webView: WKWebView, receive: @escaping @MainActor (NSColor?) -> Void) {
        self.webView = webView
        self.receive = receive
        changes = webView.publisher(for: \.isLoading).combineLatest(webView.publisher(for: \.url))
            .sink { [weak self] loading, url in
                MainActor.assumeIsolated {
                    guard !loading, url != nil else { return }
                    self?.sample(after: Self.settling)
                }
            }
    }

    deinit { sampling?.cancel() }

    // MARK: - Actions - Navigation

    /// A new document arrived, which has drawn nothing yet.
    func committed() {
        guard remembers, let host = webView?.url?.host(), let color = Self.colors[host] else { return }
        receive(color)
    }

    /// The document drew for the first time.
    func painted() { sample(after: .zero) }

    // MARK: - Actions - Sampling

    private func sample(after delay: Duration) {
        sampling?.cancel()
        sampling = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let webView = self.webView, webView.bounds.width > 1 else { return }
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(x: 0, y: 0, width: webView.bounds.width, height: 1)
            guard let image = try? await webView.takeSnapshot(configuration: configuration), !Task.isCancelled else {
                return
            }
            let color = Self.color(of: image)
            if self.remembers, let host = webView.url?.host() {
                if Self.colors.count >= Self.maximumSites { Self.colors.removeAll() }
                Self.colors[host] = color
            }
            self.receive(color)
        }
    }

    /// The color `image` shows from side to side, or nil when it shows more than one.
    private static func color(of image: NSImage) -> NSColor? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        var pixels = [UInt8](repeating: 0, count: samples * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: samples, height: 1, bitsPerComponent: 8, bytesPerRow: samples * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(source, in: CGRect(x: 0, y: 0, width: samples, height: 1))
            return true
        }
        guard drawn else { return nil }
        let channels = (0..<4).map { channel in (0..<samples).map { Int(pixels[$0 * 4 + channel]) } }
        guard channels.allSatisfy({ ($0.max() ?? 0) - ($0.min() ?? 0) <= tolerance }), channels[3][0] == 255 else {
            return nil
        }
        let middle = channels.map { CGFloat($0[samples / 2]) / 255 }
        return NSColor(srgbRed: middle[0], green: middle[1], blue: middle[2], alpha: 1)
    }
}
