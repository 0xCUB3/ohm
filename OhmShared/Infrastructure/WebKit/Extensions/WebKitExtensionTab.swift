import WebKit

/// A page as extensions see it: one tab of the window showing its Space.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionTab: NSObject, WKWebExtensionTab {
    // MARK: - Variables

    let pageID: UUID
    private(set) weak var page: WebKitEnginePage?
    private weak var profile: WebKitExtensionProfile?
    private var observations: [NSKeyValueObservation] = []

    // MARK: - Initializers

    init(page: WebKitEnginePage, profile: WebKitExtensionProfile) {
        pageID = page.id
        self.page = page
        self.profile = profile
        super.init()
        observe(\.url, as: .URL)
        observe(\.title, as: .title)
        observe(\.isLoading, as: .loading)
    }

    private func observe<Value>(
        _ keyPath: KeyPath<WKWebView, Value>, as property: WKWebExtension.TabChangedProperties
    ) {
        guard let webView = page?.webView else { return }
        observations.append(
            webView.observe(keyPath) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.profile?.changed(property, of: self)
                }
            })
    }

    // MARK: - Actions - State

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        profile?.window(holding: self)
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? { page?.webView }
    func title(for context: WKWebExtensionContext) -> String? { page?.webView.title }
    func url(for context: WKWebExtensionContext) -> URL? { page?.webView.url }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { page?.webView.isLoading == false }
    func size(for context: WKWebExtensionContext) -> CGSize { page?.webView.bounds.size ?? .zero }
    func zoomFactor(for context: WKWebExtensionContext) -> Double { (page?.webView.pageZoom).map(Double.init) ?? 1 }

    func isSelected(for context: WKWebExtensionContext) -> Bool {
        profile?.window(holding: self)?.pool?.activePage?.corePage.id == pageID
    }

    func isPinned(for context: WKWebExtensionContext) -> Bool {
        profile?.window(holding: self)?.model(of: self)?.placement == .pinned
    }

    // MARK: - Actions - Changes

    func activate(for context: WKWebExtensionContext) async throws {
        guard let window = profile?.window(holding: self), let pool = window.pool, let tab = window.model(of: self)
        else { return }
        pool.browser.selectTab(tab.id)
        pool.select()
    }

    func close(for context: WKWebExtensionContext) async throws {
        guard let window = profile?.window(holding: self), let pool = window.pool, let tab = window.model(of: self),
            let space = pool.browser.shownSpace
        else { return }
        pool.browser.closeSessionTab(tab.id, in: space.id)
        pool.select()
    }
}
