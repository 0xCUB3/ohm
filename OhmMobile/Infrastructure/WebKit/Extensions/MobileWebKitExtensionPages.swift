import UIKit
import WebKit

/// Shows an extension's own pages, such as its settings, in a modal sheet on
/// iPhone and iPad. WebKit runs such a page only in a view built for that
/// extension, which a browser tab's never is.
@MainActor
final class WebKitExtensionPages: NSObject, UIAdaptivePresentationControllerDelegate, WKUIDelegate,
    WKNavigationDelegate
{
    // MARK: - Static Variables

    /// How soon after a person used an extension it may open a page of its own.
    private static let actionLifetime: TimeInterval = 5

    // MARK: - Variables

    private unowned let store: WebKitExtensionStore
    private var sheets: [ObjectIdentifier: UINavigationController] = [:]
    private var lastAction = Date.distantPast
    /// Whether the person is using an extension.
    var hasPersonActed: Bool { Date.now.timeIntervalSince(lastAction) < Self.actionLifetime }

    // MARK: - Initializers

    init(store: WebKitExtensionStore) {
        self.store = store
    }

    // MARK: - Actions - Showing

    func personActed() { lastAction = .now }

    /// An extension asked for the page itself, which it may only while the person is using it.
    func showIfPersonActed(_ url: URL, of context: WKWebExtensionContext) {
        guard hasPersonActed else { return }
        show(url, of: context)
    }

    func show(_ url: URL, of context: WKWebExtensionContext) {
        let key = ObjectIdentifier(context)
        if let navigation = sheets[key], navigation.presentingViewController != nil,
            let webView = navigation.topViewController?.view as? WKWebView
        {
            webView.load(URLRequest(url: url))
            return
        }
        guard let configuration = context.webViewConfiguration, let presenter = topPresenter() else { return }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        let page = UIViewController()
        page.view = webView
        page.title = context.webExtension.displayName ?? String(localized: "Extension")
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak page] _ in
                page?.presentingViewController?.dismiss(animated: true)
            })
        let navigation = UINavigationController(rootViewController: page)
        navigation.modalPresentationStyle = .pageSheet
        navigation.presentationController?.delegate = self
        sheets[key] = navigation
        webView.load(URLRequest(url: url))
        presenter.present(navigation, animated: true)
    }

    // MARK: - Actions - Sheet

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        let dismissed = presentationController.presentedViewController
        sheets = sheets.filter { $0.value !== dismissed }
    }

    // MARK: - Actions - Navigation

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        open(navigationAction.request.url)
        return nil
    }

    /// A link to the web leaves the extension's sheet for a browser tab.
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url,
            url.webScheme != nil
        else { return .allow }
        open(url)
        return .cancel
    }

    private func open(_ url: URL?) {
        guard let url, url.webScheme != nil else { return }
        for sheet in sheets.values where sheet.presentingViewController != nil {
            sheet.presentingViewController?.dismiss(animated: true)
        }
        store.openInBrowser(url)
    }

    private func topPresenter() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        return window.flatMap(WebKitExtensionPopup.topViewController(in:))
    }
}
