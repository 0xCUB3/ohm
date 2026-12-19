import SwiftUI
import UIKit
import WebKit

struct OrbitSandboxedVisualWebView: UIViewRepresentable {
    // MARK: - Variables

    let html: String
    @Binding var contentHeight: CGFloat

    // MARK: - UIViewRepresentable

    func makeCoordinator() -> OrbitAskVisualDocument {
        let contentHeight = $contentHeight
        return OrbitAskVisualDocument { height in
            if abs(contentHeight.wrappedValue - height) > 2 {
                contentHeight.wrappedValue = height
            }
        }
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = context.coordinator.makeWebView(html: html)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.loadIfNeeded(html, in: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: OrbitAskVisualDocument) {
        OrbitAskVisualDocument.dismantle(webView)
    }
}
