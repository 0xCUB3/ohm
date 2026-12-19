import AppKit
import SwiftUI
import WebKit

struct OrbitSandboxedVisualWebView: NSViewRepresentable {
    // MARK: - Variables

    let html: String
    @Binding var contentHeight: CGFloat

    // MARK: - NSViewRepresentable

    func makeCoordinator() -> OrbitAskVisualDocument {
        let contentHeight = $contentHeight
        return OrbitAskVisualDocument { height in
            if abs(contentHeight.wrappedValue - height) > 2 {
                contentHeight.wrappedValue = height
            }
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = context.coordinator.makeWebView(html: html)
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.loadIfNeeded(html, in: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: OrbitAskVisualDocument) {
        OrbitAskVisualDocument.dismantle(webView)
    }
}
