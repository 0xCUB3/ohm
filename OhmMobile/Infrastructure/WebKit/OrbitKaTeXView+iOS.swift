import SwiftUI
import UIKit
import WebKit

/// Full offline KaTeX + rich Markdown view that self-sizes smoothly to its rendered height.
struct OrbitKaTeXMarkdownView: View {
    // MARK: - Variables

    let text: String
    var fontSize: CGFloat = 13.5
    var useSerif: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeight: CGFloat = 44
    @State private var isPainted = false

    // MARK: - View

    var body: some View {
        OrbitKaTeXWebViewRepresentable(
            text: text,
            fontSize: fontSize,
            useSerif: useSerif,
            isDark: colorScheme == .dark,
            measuredHeight: $measuredHeight,
            isPainted: $isPainted
        )
        .frame(maxWidth: .infinity)
        .frame(height: max(24, measuredHeight))
        .opacity(isPainted ? 1 : 0)
        .animation(.easeOut(duration: 0.08), value: isPainted)
    }
}

private struct OrbitKaTeXWebViewRepresentable: UIViewRepresentable {
    // MARK: - Variables

    let text: String
    let fontSize: CGFloat
    let useSerif: Bool
    let isDark: Bool
    @Binding var measuredHeight: CGFloat
    @Binding var isPainted: Bool

    // MARK: - UIViewRepresentable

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

    func makeUIView(context: Context) -> WKWebView {
        if let warm = OrbitKaTeXWebViewPool.shared.acquire() {
            context.coordinator.attach(to: warm, reused: true)
            return warm
        }
        let config = OrbitKaTeXDocument.makeBaseConfiguration(coordinator: context.coordinator)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.backgroundColor = .clear
        context.coordinator.attach(to: webView, reused: false)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(text: text, fontSize: fontSize, useSerif: useSerif, isDark: isDark, in: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: OrbitKaTeXCoordinator) {
        coordinator.detach(from: webView, recycle: false)
    }
}
