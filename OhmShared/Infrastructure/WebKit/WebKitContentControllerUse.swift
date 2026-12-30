import WebKit

/// That a page uses its content controller, and what Ohm's blocking put in it.
/// A controller and what hears its scripts keep each other, scripts and all,
/// until someone takes those out, so once no page uses it they go together. A
/// popup shares its opener's, and may outlive it, so what the controller holds
/// is known here rather than by either page.
@MainActor
final class WebKitContentControllerUse {
    // MARK: - Static Variables

    private static let uses = NSMapTable<WKUserContentController, WebKitContentControllerUse>.weakToWeakObjects()

    // MARK: - Variables

    private let controller: WKUserContentController
    /// The pages that chose their rules for the site they show.
    private let ruleSessions = NSHashTable<BrowserPageContentRuleSession>.weakObjects()
    /// Ohm's rules in the controller, once a page chose its own.
    private var ruleLists: [WKContentRuleList]?
    /// The scriptlets in the controller, once a page asked for them.
    private var scriptlets: BrowserPageScriptletSession?

    // MARK: - Initializers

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

    // MARK: - Actions - Content blocking

    /// Puts the rules `session` wants in the controller, which held the
    /// session's `original` ones when no page chose before it.
    func apply(_ session: BrowserPageContentRuleSession, builtWith original: [WKContentRuleList]) {
        ruleSessions.add(session)
        install(session.ruleLists, over: ruleLists ?? original)
    }

    /// Forgets `session`, whose page is gone, and gives the pages left the
    /// rules they want.
    func leave(_ session: BrowserPageContentRuleSession) {
        ruleSessions.remove(session)
        guard let ruleLists, let left = ruleSessions.allObjects.first else { return }
        install(left.ruleLists, over: ruleLists)
    }

    /// WebKit applies a controller's rules to every page that shares it, so a
    /// page on a site where Ohm blocks nothing keeps them out for all of them.
    private func install(_ wanted: [WKContentRuleList], over installed: [WKContentRuleList]) {
        let desired = ruleSessions.allObjects.contains(where: \.ruleLists.isEmpty) ? [] : wanted
        ruleLists = desired
        guard !installed.elementsEqual(desired, by: ===) else { return }
        installed.forEach(controller.remove)
        desired.forEach(controller.add)
    }

    /// The scriptlets of the controller's pages, which `core` answers for the
    /// page that owns it.
    func scriptlets(core: OhmKernel, spaceID: UUID) -> BrowserPageScriptletSession {
        if let scriptlets { return scriptlets }
        let created = BrowserPageScriptletSession(core: core, spaceID: spaceID)
        scriptlets = created
        return created
    }
}
