import UIKit

/// One site's request, as Safari's alert on the window that shows its page.
/// Like Safari's, it offers no choice to remember, so an answer covers this
/// request alone and nothing is saved, in a private page or any other.
@MainActor
final class BrowserSitePermissionAlert {
    // MARK: - Variables

    private let alert: UIAlertController
    private var answer: (@MainActor (BrowserSitePermissionPromptResponse) -> Void)?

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
    /// window that can show none answers as declined.
    func show(on window: UIWindow, answer: @escaping @MainActor (BrowserSitePermissionPromptResponse) -> Void) {
        self.answer = answer
        guard var presenter = window.rootViewController else { return finish(.denyOnce) }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed { presenter = presented }
        presenter.present(alert, animated: true)
    }

    /// The page went, so nobody waits on an answer.
    func close() {
        guard answer != nil else { return }
        alert.presentingViewController?.dismiss(animated: true)
        finish(.denyOnce)
    }

    private func finish(_ response: BrowserSitePermissionPromptResponse) {
        guard let answer else { return }
        self.answer = nil
        answer(response)
    }
}
