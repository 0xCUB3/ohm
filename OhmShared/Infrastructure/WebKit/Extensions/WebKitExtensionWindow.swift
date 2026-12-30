import WebKit

/// Shared browser window wrapper exposed to extensions in `WKWebExtensionContext`.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionWindow: NSObject, WKWebExtensionWindow {
    // MARK: - Variables

    private(set) weak var pool: BrowserPlatformPagePool?
    private weak var profile: WebKitExtensionProfile?

    // MARK: - Initializers

    init(pool: BrowserPlatformPagePool, profile: WebKitExtensionProfile) {
        self.pool = pool
        self.profile = profile
    }

    // MARK: - Actions - State

    func model(of tab: WebKitExtensionTab) -> TabStateModel? {
        guard let pool, let space = pool.browser.shownSpace else { return nil }
        if let tabID = pool.browser.core.state.pagesStorage[tab.pageID]?.tabID {
            guard pool.residentPage(ofTab: tabID)?.corePage.id == tab.pageID else { return nil }
            return space.shownTab(tabID)
        }
        return nil
    }

    /// The tabs with a live page. One that is unloaded has none to show an extension.
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        pool?.browser.shownSpace?.tabs.models.compactMap { tab in
            pool?.residentPage(ofTab: tab.id).flatMap { profile?.tabs[$0.corePage.id] }
        } ?? []
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        pool?.activePage.flatMap { profile?.tabs[$0.corePage.id] }
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect { pool?.extensionWindowFrame ?? .null }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { pool?.extensionWindowScreenFrame ?? .null }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        pool?.extensionWindowState ?? .normal
    }

    func focus(for context: WKWebExtensionContext) async throws {
        pool?.focusExtensionWindow()
    }
}
