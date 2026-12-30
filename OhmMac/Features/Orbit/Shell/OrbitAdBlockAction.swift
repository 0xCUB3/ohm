import SwiftUI

/// Shared per-site Ad Blocker pause/resume action used consistently across
/// tab context menus, the Command Palette, and the WebKit page context menu.
@MainActor
struct OrbitAdBlockAction {
    let siteSwitch: SiteContentBlockingSwitch

    init?(core: OhmKernel, spaceID: UUID?, url: URL?) {
        guard let siteSwitch = SiteContentBlockingSwitch(core: core, spaceID: spaceID, url: url) else {
            return nil
        }
        self.siteSwitch = siteSwitch
    }

    var isBlocking: Bool { siteSwitch.blocks }
    var host: String { siteSwitch.origin.host }

    var title: String { siteSwitch.menuTitle }

    var systemImage: String { siteSwitch.menuSystemImage }

    /// Toggles per-site content blocking in `core`, reconciles blocking across
    /// active pages, and reloads the affected page.
    @discardableResult
    func perform(
        core: OhmKernel, pages: BrowserPagePool, targetPage: BrowserPage?,
        stillCurrent: @escaping @MainActor () -> Bool = { true }
    ) -> Bool {
        if let targetPage {
            guard
                SiteContentBlockingSwitch(core: core, spaceID: siteSwitch.spaceID, url: targetPage.live.documentURL)
                    == siteSwitch
            else { return false }
        }
        guard (try? core.send(siteSwitch.intent)) != nil else { return false }
        let url = targetPage?.live.documentURL
        Task { @MainActor in
            await pages.reconcileContentBlocking()
            guard stillCurrent(), let target = targetPage, let url, target.live.documentURL == url,
                target.spaceID == siteSwitch.spaceID,
                SiteContentBlockingSwitch(core: core, spaceID: target.spaceID, url: url)?.blocks == !isBlocking
            else { return }
            // Not the reload button's, which stops a page that is still loading.
            target.reload()
        }
        return true
    }
}
