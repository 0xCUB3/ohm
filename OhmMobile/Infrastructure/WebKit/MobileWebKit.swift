import UIKit
import WebKit

/// What only iPhone and iPad WebKit pages need, which WebKit's binding applies
/// as it builds a page: the presentation WebKit recommends, inline media that
/// waits for the person, and the web view.
@MainActor
enum MobileWebKit {
    // MARK: - Static Variables

    static let preferredContentMode = WKWebpagePreferences.ContentMode.recommended

    /// Keeps every video, including ones a page adds later, playing inline
    /// rather than taking over the screen.
    static let inlineVideoScript = WKUserScript(
        source: """
            (() => {
              const mark = (video) => {
                if (!(video instanceof HTMLVideoElement)) return;
                if (!video.hasAttribute('playsinline')) video.setAttribute('playsinline', '');
                if (!video.hasAttribute('webkit-playsinline')) video.setAttribute('webkit-playsinline', '');
              };

              const markAll = () => {
                document.querySelectorAll?.('video').forEach(mark);
              };

              const onMediaEvent = (event) => {
                mark(event.target instanceof HTMLVideoElement ? event.target : event.composedPath?.()[0]);
              };
              for (const type of ['loadstart', 'play', 'loadedmetadata']) {
                document.addEventListener(type, onMediaEvent, { capture: true, passive: true });
              }

              if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', markAll, { once: true });
              } else {
                markAll();
              }
              if (document.readyState !== 'complete') {
                globalThis.addEventListener('load', markAll, { once: true });
              }
            })();
            """,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false,
        in: .ohm
    )

    // MARK: - Actions - Pages

    /// Adds the mobile media policy to a new page's configuration, on top of
    /// the settings both platforms share: the inactive scheduling policy above
    /// all, which lets WebKit suspend a resident background tab on the
    /// platform that jetsams.
    static func decorate(_ configuration: WKWebViewConfiguration) {
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.userContentController.addUserScript(inlineVideoScript)
    }

    /// The web view over `configuration`, one the binding assembled or one
    /// WebKit made for a popup.
    static func makeWebView(configuration: WKWebViewConfiguration) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.underPageBackgroundColor = .clear
        return webView
    }

    // MARK: - Actions - Snapshots

    /// The pixels of `image`, a snapshot WebKit took of a page, and how many
    /// of them make a point.
    static func bitmap(of image: UIImage) -> (image: CGImage, scale: CGFloat)? {
        guard let bitmap = image.cgImage else { return nil }
        return (bitmap, CGFloat(bitmap.width) / max(image.size.width, 1))
    }
}
