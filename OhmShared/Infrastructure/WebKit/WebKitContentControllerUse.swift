import WebKit

/// That a page uses its content controller. A controller and what hears its
/// scripts keep each other, scripts and all, until someone takes those out,
/// so once no page uses it they go together. A popup shares its opener's, and
/// may outlive it.
@MainActor
final class WebKitContentControllerUse {
    private static let uses = NSMapTable<WKUserContentController, WebKitContentControllerUse>.weakToWeakObjects()

    private let controller: WKUserContentController

    static func of(_ controller: WKUserContentController) -> WebKitContentControllerUse {
        if let use = uses.object(forKey: controller) { return use }
        let use = WebKitContentControllerUse(controller)
        uses.setObject(use, forKey: controller)
        return use
    }

    private init(_ controller: WKUserContentController) { self.controller = controller }

    deinit {
        Task { @MainActor [controller] in
            controller.removeAllScriptMessageHandlers()
            controller.removeAllUserScripts()
        }
    }
}
