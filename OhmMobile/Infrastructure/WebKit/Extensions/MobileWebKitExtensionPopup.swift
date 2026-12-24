import UIKit

/// The one popup of an extension WebKit shows on iPhone and iPad: a popover
/// anchored to the page menu on iPad, and a sheet on iPhone or in a narrow
/// window.
@MainActor
final class WebKitExtensionPopup: NSObject, UIPopoverPresentationControllerDelegate {
    // MARK: - Variables

    private weak var viewController: UIViewController?
    private weak var window: UIWindow?
    private var extensionID: String?

    // MARK: - Actions - Showing

    func show(_ viewController: UIViewController, of extensionID: String, in window: UIWindow) {
        close()
        guard let presenter = Self.topViewController(in: window) else { return }
        self.viewController = viewController
        self.extensionID = extensionID
        self.window = window

        let usesPopover =
            UIDevice.current.userInterfaceIdiom == .pad && presenter.traitCollection.horizontalSizeClass == .regular
        if usesPopover {
            viewController.modalPresentationStyle = .popover
            if let popover = viewController.popoverPresentationController {
                let source = MobileExtensionAnchor.source(in: window)
                popover.sourceView = source.view
                popover.sourceRect = source.rect
                popover.permittedArrowDirections = [.up, .down]
                popover.delegate = self
            }
        } else {
            viewController.modalPresentationStyle = .pageSheet
            if let sheet = viewController.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
            if let presentation = viewController.presentationController {
                presentation.delegate = self
            }
        }

        presenter.present(viewController, animated: true)
    }

    func closes(_ extensionID: String) -> Bool {
        if let viewController, viewController.presentingViewController != nil, self.extensionID == extensionID {
            close()
            return true
        }
        return false
    }

    func shown(in window: UIWindow?) -> String? {
        guard let viewController, viewController.presentingViewController != nil, self.window === window else {
            return nil
        }
        return extensionID
    }

    func close() {
        viewController?.presentingViewController?.dismiss(animated: true)
        clear()
    }

    private func clear() {
        viewController = nil
        window = nil
        extensionID = nil
    }

    // MARK: - Actions - Delegate

    func adaptivePresentationStyle(
        for controller: UIPresentationController, traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle {
        .none
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === viewController {
            clear()
        }
    }

    // MARK: - Actions - Presentation

    static func topViewController(in window: UIWindow) -> UIViewController? {
        var current = window.rootViewController
        while let presented = current?.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }
}
