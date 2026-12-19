import WebKit

extension WebKitEnginePage {
    // MARK: - Actions

    /// Installs the page-world network tap script from each next document's start and in the
    /// current document. Never installs in a private page or a popup sharing its opener's controller.
    func installNetworkTap(source: String) {
        guard !isPrivate, ownsUserContentController else { return }
        let controller = webView.configuration.userContentController
        guard !controller.userScripts.contains(where: { $0.source == source }) else { return }
        controller.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        webView.evaluateJavaScript(source, in: nil, in: .page) { _ in }
    }
}
