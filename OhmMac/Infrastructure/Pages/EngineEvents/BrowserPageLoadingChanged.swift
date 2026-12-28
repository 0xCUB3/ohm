/// An engine that reports its own navigations says whether the page is
/// loading; each report that it is not ends the navigation in progress.
struct BrowserPageLoadingChanged: BrowserPageEngineEvent {
    // MARK: - Variables

    let isLoading: Bool

    // MARK: - Actions - Page

    func apply(to page: BrowserPage) {
        guard !isLoading else { return }
        page.topColor.settled()
        page.linkDrag?.didFinishNavigation()
        // A navigation that failed or turned into a download ends here
        // without committing.
        page.linkHover?.didFailNavigation()
        page.mediaSessionCoordinator?.didFinishNavigation()
        OhmPagePreviewCoordinator.shared.pageDidFinishLoad(page)
        if page.hasCommittedNavigationAwaitingCompletion {
            page.hasCommittedNavigationAwaitingCompletion = false
            page.completedNavigationCount += 1
            Task { [weak page] in await page?.refreshReaderModeAvailability() }
            Task { [weak page] in await page?.translation.look(at: page?.translationDocument) }
        }
    }
}
