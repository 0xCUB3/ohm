import AppKit
import SwiftUI
import WebKit

/// Pre-render snapshot cache for KaTeX `WKWebView`s on macOS so Split View paints
/// finished math threads on frame 0 without flash or reflow.
@MainActor
enum OrbitKaTeXPrewarmer {
    // MARK: - Actions

    static func preRender(
        text: String,
        fontSize: CGFloat = 14.5,
        useSerif: Bool = false,
        isDark: Bool,
        width: CGFloat = 584
    ) {
        guard OrbitKaTeXDetector.containsMath(text) else { return }
        OrbitKaTeXSnapshotCache.shared.preRender(
            text: text,
            fontSize: fontSize,
            useSerif: useSerif,
            isDark: isDark,
            width: width
        )
    }
}

@MainActor
private final class OrbitKaTeXSnapshotCache {
    // MARK: - Static Variables

    static let shared = OrbitKaTeXSnapshotCache()

    // MARK: - Variables

    private var cachedKey = ""
    private var cachedHeight: CGFloat = 0
    private var cachedSnapshot: NSImage?

    // MARK: - Actions

    func snapshot(for key: String) -> (image: NSImage, height: CGFloat)? {
        guard key == cachedKey, let img = cachedSnapshot, cachedHeight > 8 else { return nil }
        return (img, cachedHeight)
    }

    func preRender(text: String, fontSize: CGFloat, useSerif: Bool, isDark: Bool, width: CGFloat) {
        let key = OrbitKaTeXWebViewPool.cacheKey(text: text, fontSize: fontSize, useSerif: useSerif, isDark: isDark)
        guard key != cachedKey,
            let wv = OrbitKaTeXWebViewPool.shared.warmWebView,
            let json = OrbitKaTeXDocument.payloadJSON(
                text: text, fontSize: fontSize, useSerif: useSerif, isDark: isDark)
        else { return }
        wv.frame = CGRect(x: 0, y: 0, width: width, height: 1400)
        let script =
            "window.renderOrbitMarkdown(\(json)); document.getElementById('root')?.getBoundingClientRect().height || 0;"
        wv.evaluateJavaScript(script) { [weak self, weak wv] res, _ in
            guard let self, let wv, OrbitKaTeXWebViewPool.shared.warmWebView === wv else { return }
            let h = ceil(CGFloat((res as? NSNumber)?.doubleValue ?? 0))
            guard h > 12 else { return }
            wv.frame = CGRect(x: 0, y: 0, width: width, height: h)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak wv] in
                guard let self, let wv, OrbitKaTeXWebViewPool.shared.warmWebView === wv else { return }
                let cfg = WKSnapshotConfiguration()
                cfg.rect = CGRect(x: 0, y: 0, width: width, height: h)
                wv.takeSnapshot(with: cfg) { [weak self] img, _ in
                    guard let self, let img else { return }
                    self.cachedKey = key
                    self.cachedHeight = h
                    self.cachedSnapshot = img
                }
            }
        }
    }
}

/// Full offline KaTeX + rich Markdown view that self-sizes smoothly to its rendered height.
struct OrbitKaTeXMarkdownView: View {
    // MARK: - Variables

    let text: String
    var fontSize: CGFloat = 13.5
    var useSerif: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeight: CGFloat = 44
    @State private var isPainted = false

    private var cacheKey: String {
        OrbitKaTeXWebViewPool.cacheKey(
            text: text,
            fontSize: fontSize,
            useSerif: useSerif,
            isDark: colorScheme == .dark
        )
    }

    // MARK: - View

    var body: some View {
        let pre = OrbitKaTeXSnapshotCache.shared.snapshot(for: cacheKey)
        let effectiveHeight = max(24, (isPainted || pre == nil) ? measuredHeight : pre!.height)
        ZStack(alignment: .topLeading) {
            if let pre, !isPainted {
                Image(nsImage: pre.image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }

            OrbitKaTeXWebViewRepresentable(
                text: text,
                fontSize: fontSize,
                useSerif: useSerif,
                isDark: colorScheme == .dark,
                measuredHeight: $measuredHeight,
                isPainted: $isPainted
            )
            .frame(maxWidth: .infinity)
            .frame(height: effectiveHeight)
            .opacity(isPainted ? 1 : 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: effectiveHeight)
    }
}

/// Transparent `WKWebView` subclass that forwards vertical scroll wheel events to enclosing SwiftUI ScrollViews
/// while preserving text selection and horizontal scrolling on wide equations.
private final class OrbitPassthroughWKWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

private struct OrbitKaTeXWebViewRepresentable: NSViewRepresentable {
    // MARK: - Variables

    let text: String
    let fontSize: CGFloat
    let useSerif: Bool
    let isDark: Bool
    @Binding var measuredHeight: CGFloat
    @Binding var isPainted: Bool

    // MARK: - NSViewRepresentable

    func makeCoordinator() -> OrbitKaTeXCoordinator {
        let measuredHeight = $measuredHeight
        let isPainted = $isPainted
        return OrbitKaTeXCoordinator(
            text: text,
            fontSize: fontSize,
            useSerif: useSerif,
            isDark: isDark,
            onHeightChange: { next in
                if abs(measuredHeight.wrappedValue - next) > 0.5 {
                    measuredHeight.wrappedValue = next
                }
            },
            onPainted: {
                isPainted.wrappedValue = true
            }
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        if let warm = OrbitKaTeXWebViewPool.shared.acquire() {
            context.coordinator.attach(to: warm, reused: true)
            return warm
        }
        let config = OrbitKaTeXDocument.makeBaseConfiguration(coordinator: context.coordinator)
        let webView = OrbitPassthroughWKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.attach(to: webView, reused: false)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(text: text, fontSize: fontSize, useSerif: useSerif, isDark: isDark, in: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: OrbitKaTeXCoordinator) {
        coordinator.detach(from: webView, recycle: true)
    }
}
