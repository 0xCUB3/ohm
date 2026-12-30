import WebKit

/// That a page uses its content controller, which is its alone. A controller
/// and what hears its scripts keep each other, scripts and all, until someone
/// takes those out, so once the page is gone they go together.
@MainActor
final class WebKitContentControllerUse {
    // MARK: - Variables

    private let controller: WKUserContentController

    // MARK: - Initializers

    init(_ controller: WKUserContentController) { self.controller = controller }

    deinit {
        Task { @MainActor [controller] in
            controller.removeAllScriptMessageHandlers()
            controller.removeAllUserScripts()
        }
    }
}
