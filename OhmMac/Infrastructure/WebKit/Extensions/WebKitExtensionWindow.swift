import WebKit

/// A browser window as the extensions of the Space it shows see it.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionWindow: NSObject, WKWebExtensionWindow {
    // MARK: - Variables

    private(set) weak var pool: BrowserPagePool?
    private weak var profile: WebKitExtensionProfile?

    // MARK: - Initializers

    init(pool: BrowserPagePool, profile: WebKitExtensionProfile) {
        self.pool = pool
        self.profile = profile
    }

    // MARK: - Actions - State

    func model(of tab: WebKitExtensionTab) -> TabStateModel? {
        pool?.browser.shownSpace?.tabs.models.first { pool?.residentPage(ofTab: $0.id)?.corePage.id == tab.pageID }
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
    func frame(for context: WKWebExtensionContext) -> CGRect { pool?.presentationWindow?.frame ?? .null }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        pool?.presentationWindow?.screen?.frame ?? .null
    }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window = pool?.presentationWindow else { return .normal }
        return window.isMiniaturized ? .minimized : window.styleMask.contains(.fullScreen) ? .fullscreen : .normal
    }

    func focus(for context: WKWebExtensionContext) async throws {
        pool?.presentationWindow?.makeKeyAndOrderFront(nil)
    }
}
