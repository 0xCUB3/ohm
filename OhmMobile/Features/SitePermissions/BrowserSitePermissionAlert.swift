import UIKit

/// One site's request, as Safari's alert on the window that shows its page.
/// Like Safari's, it offers no choice to remember, so an answer lasts until
/// the page shows another document and nothing is saved.
@MainActor
final class BrowserSitePermissionAlert {
    // MARK: - Variables

    private let alert: UIAlertController
    private var answer: (@MainActor (BrowserSitePermissionPromptResponse?) -> Void)?

    // MARK: - Initializers

    init(_ request: BrowserPagePermissionController.Request) {
        alert = UIAlertController(
            title: String(format: String(localized: request.permission.siteQuestion), request.origin.host),
            message: request.origin == request.topLevelOrigin
                ? nil : String(localized: "In a page from \(request.topLevelOrigin.host)"),
            preferredStyle: .alert)
        alert.addAction(
            UIAlertAction(title: String(localized: "Don’t Allow"), style: .cancel) { [weak self] _ in
                self?.finish(.denyOnce)
            })
        alert.addAction(
            UIAlertAction(title: String(localized: "Allow"), style: .default) { [weak self] _ in
                self?.finish(.allowOnce)
            })
    }

    // MARK: - Actions - Showing

    /// Shows the alert over whatever `window` shows, a sheet included. A
    /// window that can show none ends the request unanswered.
    func show(on window: UIWindow, answer: @escaping @MainActor (BrowserSitePermissionPromptResponse?) -> Void) {
        self.answer = answer
        guard var presenter = window.rootViewController else { return finish(nil) }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed { presenter = presented }
        guard !presenter.isBeingPresented, !presenter.isBeingDismissed, !(presenter is UIAlertController),
            presenter.presentedViewController == nil, presenter.viewIfLoaded?.window === window
        else { return finish(nil) }
        presenter.present(alert, animated: true)
        if alert.presentingViewController == nil { finish(nil) }
    }

    /// The view that shows the page went, or the request did. The person
    /// answered nothing, so a request that still waits goes on waiting.
    func close() {
        guard answer != nil else { return }
        answer = nil
        alert.presentingViewController?.dismiss(animated: true)
    }

    private func finish(_ response: BrowserSitePermissionPromptResponse?) {
        guard let answer else { return }
        self.answer = nil
        answer(response)
    }
}
