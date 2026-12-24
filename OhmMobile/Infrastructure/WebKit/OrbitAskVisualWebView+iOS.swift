import SwiftUI
import UIKit
import WebKit

/// The page an Ask visual is drawn in, which lets the chat behind it show and scroll.
final class OrbitAskVisualWebView: WKWebView {
    // MARK: - Variables

    /// Whether the page scrolls, as it does in a sheet.
    var scrollsItself = false {
        didSet { scrollView.isScrollEnabled = scrollsItself }
    }

    // MARK: - Actions

    func showNothingBehind() {
        isOpaque = false
        backgroundColor = .clear
        underPageBackgroundColor = .clear
        scrollView.backgroundColor = .clear
        scrollView.isScrollEnabled = false
        scrollView.contentInsetAdjustmentBehavior = .never
        for drag in interactions where drag is UIDragInteraction || drag is UIDropInteraction {
            removeInteraction(drag)
        }
    }
}

/// Shows a visual's page in the chat. The page belongs to the visual, which
/// may take it back or show it elsewhere.
struct OrbitAskVisualSurface: UIViewRepresentable {
    // MARK: - Variables

    let webView: OrbitAskVisualWebView

    // MARK: - UIViewRepresentable

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        hold(in: view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        hold(in: view)
    }

    static func dismantleUIView(_ view: UIView, coordinator: ()) {
        for shown in view.subviews { shown.removeFromSuperview() }
    }

    // MARK: - Actions

    private func hold(in view: UIView) {
        guard webView.superview !== view else { return }
        for shown in view.subviews { shown.removeFromSuperview() }
        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(webView)
    }
}

extension UIImage {
    /// The picture's pixels.
    var ohmCGImage: CGImage? { cgImage }
}
