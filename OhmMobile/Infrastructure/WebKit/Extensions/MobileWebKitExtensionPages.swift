import UIKit
import WebKit

/// Shows an extension's own pages, such as its settings, in a modal sheet on
/// iPhone and iPad. WebKit runs such a page only in a view built for that
/// extension, which a browser tab's never is.
@MainActor
final class WebKitExtensionPages: NSObject, UIAdaptivePresentationControllerDelegate {
    // MARK: - Variables

    private unowned let store: WebKitExtensionStore
    private var sheets: [ObjectIdentifier: UINavigationController] = [:]
    private lazy var pageDelegate = WebKitExtensionPageDelegate { [weak self] url in
        guard let self else { return }
        for sheet in sheets.values where sheet.presentingViewController != nil {
            sheet.presentingViewController?.dismiss(animated: true)
        }
        store.openInBrowser(url)
    }
    /// Whether the person is using an extension.
    var hasPersonActed: Bool { pageDelegate.hasPersonActed }

    // MARK: - Initializers

    init(store: WebKitExtensionStore) {
        self.store = store
    }

    // MARK: - Actions - Showing

    func personActed() { pageDelegate.personActed() }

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
        guard let configuration = context.webViewConfiguration,
            let presenter = UIApplication.shared.topViewController(skippingDismissing: true)
        else { return }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.uiDelegate = pageDelegate
        webView.navigationDelegate = pageDelegate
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
}
