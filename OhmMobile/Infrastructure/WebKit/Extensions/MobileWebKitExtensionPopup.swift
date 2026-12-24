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
        self.extensionID = extensionID
        self.window = window

        let usesPopover =
            UIDevice.current.userInterfaceIdiom == .pad && presenter.traitCollection.horizontalSizeClass == .regular
        let presented: UIViewController
        if usesPopover {
            presented = viewController
            presented.modalPresentationStyle = .popover
            if let popover = presented.popoverPresentationController {
                let source = MobileExtensionAnchor.source(for: extensionID, in: window)
                popover.sourceView = source.view
                popover.sourceRect = source.rect
                popover.permittedArrowDirections = [.up, .down]
                popover.delegate = self
            }
        } else {
            // WebKit pre-configures its popup controller as a popover, so wrap it in a
            // fresh controller to present a native sheet with medium and large detents.
            let container = UIViewController()
            container.view.backgroundColor = .systemBackground
            container.addChild(viewController)
            viewController.view.translatesAutoresizingMaskIntoConstraints = false
            container.view.addSubview(viewController.view)
            NSLayoutConstraint.activate([
                viewController.view.topAnchor.constraint(equalTo: container.view.topAnchor),
                viewController.view.bottomAnchor.constraint(equalTo: container.view.bottomAnchor),
                viewController.view.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
                viewController.view.trailingAnchor.constraint(equalTo: container.view.trailingAnchor),
            ])
            viewController.didMove(toParent: container)
            container.modalPresentationStyle = .pageSheet
            if let sheet = container.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
            container.presentationController?.delegate = self
            presented = container
        }

        self.viewController = presented
        presenter.present(presented, animated: true)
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
