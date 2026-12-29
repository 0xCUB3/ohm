import UIKit

/// Puts alerts and system sheets over the window's top view controller.
@MainActor
enum MobileBrowserDialogPresenter {
    // MARK: - Types

    /// One button of an alert, and what choosing it answers, given what its
    /// fields hold.
    struct Choice<Answer: Sendable> {
        let title: String
        var style = UIAlertAction.Style.default
        let answer: @MainActor (_ texts: [String]) -> Answer
    }

    // MARK: - Actions - Asking

    /// Asks in an alert. `answer` runs once: with the button chosen, or with
    /// `otherwise` when nothing can show the alert or `dismissal` closes it
    /// because its question no longer waits.
    static func ask<Answer: Sendable>(
        _ title: String, message: String, fields: [(UITextField) -> Void] = [], choices: [Choice<Answer>],
        otherwise: Answer, dismissal: BrowserPromptDismissal? = nil, in window: UIWindow? = nil,
        answer: @escaping @MainActor (Answer) -> Void
    ) {
        var waiting: (@MainActor (Answer) -> Void)? = answer
        let settle: @MainActor (Answer) -> Void = {
            waiting?($0)
            waiting = nil
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for field in fields { alert.addTextField(configurationHandler: field) }
        for choice in choices {
            alert.addAction(
                UIAlertAction(title: choice.title, style: choice.style) { [weak alert] _ in
                    settle(choice.answer(alert?.textFields?.map { $0.text ?? "" } ?? []))
                })
        }
        guard dismissal?.isDismissed != true, let presenter = UIApplication.shared.topViewController(in: window),
            !presenter.isBeingPresented, !presenter.isBeingDismissed,
            !(presenter is UIAlertController), presenter.presentedViewController == nil,
            let attached = presenter.viewIfLoaded?.window, window == nil || attached === window
        else {
            settle(otherwise)
            return
        }
        dismissal?.attach { [weak alert] in
            settle(otherwise)
            alert?.presentingViewController?.dismiss(animated: true)
        }
        presenter.present(alert, animated: true)
        if alert.presentingViewController == nil { settle(otherwise) }
    }

    static func ask<Answer: Sendable>(
        _ title: String, message: String, fields: [(UITextField) -> Void] = [], choices: [Choice<Answer>],
        otherwise: Answer, dismissal: BrowserPromptDismissal? = nil, in window: UIWindow? = nil
    ) async -> Answer {
        await withCheckedContinuation { continuation in
            ask(
                title, message: message, fields: fields, choices: choices, otherwise: otherwise,
                dismissal: dismissal, in: window
            ) { continuation.resume(returning: $0) }
        }
    }

    /// Keeps the originating web request alive while the person repairs the
    /// app-level permission in Settings, then lets the coordinator recheck it.
    static func recoverGeolocationSystemAuthorization() async {
        await recover(for: .location)
    }

    static func recoverCapture(_ device: SitePermission) async {
        await recover(for: device == .camera ? .camera : .microphone)
    }

    private static func recover(for permission: BrowserSystemPermission) async {
        guard let settingsURL = permission.settingsURL else { return }
        let title = String(localized: "\(permission.title) Access Is Off for Ohm")
        let message = String(localized: "Allow Ohm in \(permission.settingsPath), then return to continue.")
        let shouldOpen = await ask(
            title, message: message,
            choices: [
                Choice(title: String(localized: "Not Now"), style: .cancel) { _ in false },
                Choice(title: String(localized: "Open Settings")) { _ in true },
            ], otherwise: false)
        guard shouldOpen, await UIApplication.shared.open(settingsURL) else { return }
        // Waits for Ohm to step aside for Settings, then to come back.
        if UIApplication.shared.applicationState == .active {
            let resigned = await waitForNotification(UIApplication.willResignActiveNotification, timeout: .seconds(2))
            guard resigned else { return }
        }
        if UIApplication.shared.applicationState != .active {
            _ = await waitForNotification(UIApplication.didBecomeActiveNotification, timeout: nil)
        }
    }

    private static func waitForNotification(_ name: Notification.Name, timeout: Duration?) async -> Bool {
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

    /// Asks before Ohm leaves the browser for another application. Cancelling
    /// is not offered as a saved block, so declining refuses this one hand-off
    /// rather than silently muting the site for good.
    static func presentExternalApplicationPermission(
        origin: SiteOrigin, destinationURL: URL, spaceName: String
    ) async -> BrowserExternalSchemePromptResponse {
        let scheme = destinationURL.scheme?.lowercased() ?? "link"
        return await ask(
            String(localized: "Open this “\(scheme)” link in another app?"),
            message: String(
                localized:
                    "\(origin.host) wants to leave Ohm and open \(externalDestinationLabel(for: destinationURL)). The choice belongs only to the \(spaceName) Space."
            ),
            choices: [
                Choice(title: String(localized: "Cancel"), style: .cancel) { _ in .cancel },
                Choice(title: String(localized: "Open")) { _ in .open },
                Choice(title: String(localized: "Always Allow")) { _ in .openAndRemember },
            ], otherwise: .cancel)
    }

    /// Shows enough of an external URL to judge it without pasting a whole
    /// tracker-laden query string into an alert.
    static func externalDestinationLabel(for url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        if let host = url.host(), !host.isEmpty {
            return "\(scheme)://\(host)"
        }
        let remainder = url.absoluteString.dropFirst(scheme.count + 1)
        let trimmed = remainder.prefix(while: { $0 != "?" })
        return trimmed.isEmpty ? url.absoluteString : "\(scheme):\(trimmed)"
    }

    static func presentHTTPAuthentication(
        prompt: BrowserHTTPAuthenticationPrompt, spaceName: String, dismissal: BrowserPromptDismissal
    ) async -> BrowserHTTPAuthenticationPromptResponse? {
        let descriptor = prompt.descriptor
        var paragraphs: [String] = []
        if let realm = descriptor.realm, !realm.isEmpty {
            paragraphs.append(PromptLabel.realm.formatted(realm))
        }
        paragraphs.append(
            prompt.allowsSaving
                ? String(
                    localized:
                        "This sign-in belongs only to the \(spaceName) Space. Ohm saves it only after the site accepts it."
                )
                : String(
                    localized:
                        "This sign-in belongs only to the \(spaceName) Space and cannot be saved because the connection is not protected by HTTPS."
                ))
        if descriptor.previousFailureCount > 0 {
            paragraphs.append(String(localized: PromptLabel.credentialsRejected.text))
        }
        if !descriptor.isSecureTransport {
            paragraphs.append(String(localized: PromptLabel.insecureSignIn.text))
        }
        let signIn = { @MainActor (texts: [String], shouldSave: Bool) -> BrowserHTTPAuthenticationPromptResponse? in
            .init(username: texts.first ?? "", password: texts.dropFirst().first ?? "", shouldSave: shouldSave)
        }
        var choices: [Choice<BrowserHTTPAuthenticationPromptResponse?>] = [
            Choice(title: String(localized: PromptLabel.cancel.text), style: .cancel) { _ in nil },
            Choice(title: String(localized: "Sign In Once")) { signIn($0, false) },
        ]
        if prompt.allowsSaving {
            choices.append(Choice(title: String(localized: "Sign In & Save")) { signIn($0, true) })
        }
        return await ask(
            PromptLabel.signInSource.formatted(descriptor.source), message: paragraphs.joined(separator: "\n\n"),
            fields: [
                { field in
                    field.placeholder = String(localized: PromptLabel.username.text)
                    field.text = prompt.suggestedUsername
                    field.textContentType = .username
                    field.autocapitalizationType = .none
                    field.autocorrectionType = .no
                },
                { field in
                    field.placeholder = String(localized: PromptLabel.password.text)
                    field.isSecureTextEntry = true
                    field.textContentType = .password
                },
            ], choices: choices, otherwise: nil, dismissal: dismissal)
    }

    // MARK: - Actions - Presenting

    /// Hands the finished download at `url` to `destination`, or says the
    /// file is gone when it is no longer there.
    static func openDownloadedFile(at url: URL, in destination: BrowserUtilityDownloadDestination) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            BrowserNoticeCenter.shared.post(
                .failure(String(localized: "Ohm can’t find this file. It may have been moved or deleted.")))
            return
        }
        destination.send(url, to: MobileBrowserFilePresenter())
    }

    /// Presents `viewController` over the top view controller. Where it shows
    /// as a popover, it floats at the bottom of the window.
    static func present(_ viewController: UIViewController) {
        guard let presenter = UIApplication.shared.topViewController(), !presenter.isBeingPresented,
            !presenter.isBeingDismissed,
            !(presenter is UIAlertController), presenter.presentedViewController == nil,
            presenter.viewIfLoaded?.window != nil
        else { return }
        if let popover = viewController.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        presenter.present(viewController, animated: true)
    }
}

// MARK: - Window & Presentation

@MainActor
extension UIApplication {
    /// The key window of the foreground-active scene, falling back to any scene's key window.
    var ohmKeyWindow: UIWindow? {
        let scenes = connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)
            ?? scenes.lazy.flatMap(\.windows).first(where: \.isKeyWindow)
    }

    /// Walks presented view controllers from `window` (or `ohmKeyWindow`).
    func topViewController(in window: UIWindow? = nil, skippingDismissing: Bool = false) -> UIViewController? {
        var current = (window ?? ohmKeyWindow)?.rootViewController
        while let presented = current?.presentedViewController, !skippingDismissing || !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    /// Resigns whichever responder currently holds the keyboard.
    func dismissKeyboard() {
        sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
