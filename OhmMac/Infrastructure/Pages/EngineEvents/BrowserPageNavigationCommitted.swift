import Foundation

/// An engine that reports its own navigations committed a new document at
/// `url`, which finished too unless it still loads.
///
/// The page's full screen is left as it is: a navigation within the document,
/// such as a slide's hash or a site's next video, keeps it, and the engine
/// reports a page that leaves it with its document.
struct BrowserPageNavigationCommitted: BrowserPageEngineEvent {
    // MARK: - Variables

    let url: URL?
    let isLoading: Bool

    // MARK: - Actions - Page

    func apply(to page: BrowserPage) {
        page.topColor.committed()
        page.zoomSession.committed(url)
        page.hasCommittedNavigationAwaitingCompletion = isLoading
        page.webContentFailureMessage = nil
        page.linkHover?.didCommitNavigation()
        page.mediaSessionCoordinator?.didCommitNavigation()
        page.committedNavigationCount += 1
        OhmPagePreviewCoordinator.shared.markPageDirty(page.enginePage.id, reinstallObserver: !isLoading)
        if !isLoading {
            page.completedNavigationCount += 1
            Task { [weak page] in await page?.refreshReaderModeAvailability() }
            Task { [weak page] in await page?.translation.look(at: page?.translationDocument) }
        }
        let authentication = page.httpAuthenticationSession
        Task { await authentication.authenticationSucceeded() }
        page.synchronizePopupPermission(for: url)
        page.sitePermissionSession.synchronize(for: url)
        Task { [weak page] in await page?.installWebAuthnPageBridgeIfNeeded() }
    }
}
