import Foundation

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

    var title: String {
        isBlocking
            ? String(localized: "Pause Ad Blocker on \(host)")
            : String(localized: "Resume Ad Blocker on \(host)")
    }

    var systemImage: String {
        isBlocking ? "shield.slash" : "shield.checkmark"
    }

    /// Toggles per-site content blocking in `core`, reconciles blocking across
    /// active pages, and reloads the affected page.
    @discardableResult
    func perform(core: OhmKernel, pages: BrowserPagePool, targetPage: BrowserPage? = nil) -> Bool {
        guard (try? core.send(siteSwitch.intent)) != nil else { return false }
        Task { @MainActor in
            await pages.reconcileContentBlocking()
            if let targetPage {
                targetPage.performReload(.standard)
            } else {
                pages.reload(.standard)
            }
        }
        return true
    }
}
