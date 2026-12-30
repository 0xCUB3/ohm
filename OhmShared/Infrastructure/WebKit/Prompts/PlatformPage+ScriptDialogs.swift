import Foundation
import WebKit

/// The alerts, confirmations and prompts a page's script opens, asked through
/// the core.
extension BrowserPlatformPage {
    @objc(webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        askScriptDialog(.alert, message: message, defaultText: nil, frame: frame) { _, _ in completionHandler() }
    }

    @objc(webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        askScriptDialog(.confirm, message: message, defaultText: nil, frame: frame) { accepted, _ in
            completionHandler(accepted)
        }
    }

    @objc(webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:)
    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        askScriptDialog(.prompt, message: prompt, defaultText: defaultText, frame: frame) { accepted, text in
            completionHandler(accepted ? text ?? "" : nil)
        }
    }

    /// Asks the core the script dialog `frame`'s document opened, which this
    /// page shows once the core asks the person. A page WebKit's binding did
    /// not build has no one to ask, and declines.
    func askScriptDialog(
        _ kind: JavaScriptDialogKind, message: String, defaultText: String?, frame: WKFrameInfo,
        answer: @escaping @MainActor (Bool, String?) -> Void
    ) {
        guard let webKitPage = webKitEnginePage else { return answer(false, nil) }
        webKitPage.ask(
            ScriptDialogQuestion(
                kind: kind, message: message, defaultText: defaultText ?? "",
                sourceURL: frame.request.url?.absoluteString ?? ""),
            answer: answer)
    }

    /// Host plus port only when it differs from the scheme's default.
    static func scriptDialogSourceLabel(for request: URLRequest) -> String {
        guard let url = request.url, let host = url.host(), !host.isEmpty else { return ProductIdentity.name }
        guard let port = url.port else { return host }
        return AuthenticationSource.label(
            host: host, port: port, scheme: url.scheme, emptyHostLabel: ProductIdentity.name)
    }

    /// Shows enough of an external URL to judge it without pasting a tracker-laden query string into an alert.
    static func externalDestinationLabel(for url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        if let host = url.host(), !host.isEmpty { return "\(scheme)://\(host)" }
        let trimmed = url.absoluteString.dropFirst(scheme.count + 1).prefix { $0 != "?" }
        return trimmed.isEmpty ? url.absoluteString : "\(scheme):\(trimmed)"
    }

    /// Shared alert body for HTTP authentication challenges across macOS and iOS.
    static func httpAuthenticationMessage(prompt: BrowserHTTPAuthenticationPrompt, spaceName: String) -> String {
        let descriptor = prompt.descriptor
        var parts: [String] = []
        if let realm = descriptor.realm, !realm.isEmpty { parts.append(PromptLabel.realm.formatted(realm)) }
        parts.append(
            prompt.allowsSaving
                ? String(
                    localized:
                        "This sign-in belongs only to the \(spaceName) Space. Ohm saves it only after the site accepts it."
                )
                : String(
                    localized:
                        "This sign-in belongs only to the \(spaceName) Space and cannot be saved because the connection is not protected by HTTPS."
                ))
        if descriptor.previousFailureCount > 0 { parts.append(String(localized: PromptLabel.credentialsRejected.text)) }
        if !descriptor.isSecureTransport { parts.append(String(localized: PromptLabel.insecureSignIn.text)) }
        return parts.joined(separator: "\n\n")
    }

    /// Shared button label lookup for script dialogs with localized fallbacks.
    static func scriptDialogButtonTitle(
        _ display: PromptDisplay?, default isDefault: Bool, fallback: PromptLabel
    ) -> String {
        let matched =
            isDefault ? display?.actions.first(where: \.isDefault) : display?.actions.first(where: \.answersEscape)
        return matched?.title ?? String(localized: fallback.text)
    }

    /// Waits for a single main-actor notification, optionally bounded by `timeout`.
    static func waitForNotification(_ name: Notification.Name, timeout: Duration?) async -> Bool {
        await withCheckedContinuation { continuation in
            var done = false
            var observer: NSObjectProtocol?
            var timer: Task<Void, Never>?
            let finish: @MainActor (Bool) -> Void = { matched in
                guard !done else { return }
                done = true
                timer?.cancel()
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
                continuation.resume(returning: matched)
            }
            observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { finish(true) }
            }
            if let timeout {
                timer = Task { @MainActor in
                    try? await Task.sleep(for: timeout)
                    finish(false)
                }
            }
        }
    }
}
