import SwiftUI

/// Offers the page a window shows to the person's other devices, where Ohm's
/// icon then waits in the Dock or the app switcher, as Safari does. Nothing
/// from a private window, a locked Space or an isolated launch is offered.
struct BrowserHandoff: ViewModifier {
    // MARK: - Types

    private struct Page: Equatable {
        let url: URL
        let title: String
    }

    // MARK: - Variables

    let browser: BrowserStore
    let access: BrowserSpaceAccessController
    /// Whether the person is in this window.
    let isActive: Bool

    @State private var activity: NSUserActivity?

    private var page: Page? {
        guard isActive, !BrowserLaunchEnvironment.current.requiresIsolation,
            !browser.isPrivateBrowsing, let space = browser.shownSpace, !access.isLocked(space),
            let tab = browser.shownTab, tab.surface == .webPage, let url = tab.url.flatMap(URL.init(string:)),
            url.webScheme != nil, let clean = browser.core.linkToCopy(url, title: tab.title).url
        else { return nil }
        return Page(url: clean, title: tab.title)
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .onChange(of: page, initial: true) { _, page in offer(page) }
            .onDisappear { offer(nil) }
    }

    // MARK: - Actions

    private func offer(_ page: Page?) {
        guard let page else {
            activity?.invalidate()
            activity = nil
            return
        }
        let offered = activity ?? NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        offered.webpageURL = page.url
        offered.title = page.title
        offered.isEligibleForHandoff = true
        offered.isEligibleForSearch = false
        offered.isEligibleForPublicIndexing = false
        offered.becomeCurrent()
        activity = offered
    }
}
