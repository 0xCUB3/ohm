import OhmCore
import OhmPageProbe
import SwiftUI

/// Offers only the active window's ordinary web page to the person's other devices.
struct BrowserHandoff: ViewModifier {
    // MARK: - Types

    /// The live page belongs to this window. Two scenes can show the same tab at different places.
    enum Source: PreferenceKey {
        static var defaultValue: BrowserPlatformPage? { nil }
        static func reduce(value: inout BrowserPlatformPage?, nextValue: () -> BrowserPlatformPage?) {
            value = nextValue() ?? value
        }
    }

    struct Page: Equatable {
        let tabID: UUID
        let url: URL
        let link: BrowserCopiedLink
        let title: String
        let source: BrowserPlatformPage?
        let document: Int
        let playing: Bool

        func address(at place: PagePlace?) -> URL? {
            guard let clean = link.url, let place else { return link.url }
            return PageReference(page: clean, place: place).url
        }
    }

    // MARK: - Variables

    let browser: BrowserStore
    let access: BrowserSpaceAccessController
    let isActive: Bool

    @State private var activity: NSUserActivity?
    @State private var capture: Task<Void, Never>?
    @State private var stopObserving: () -> Void = {}

    // MARK: - Body

    func body(content: Content) -> some View {
        content.backgroundPreferenceValue(Source.self) { source in
            Color.clear
                .onChange(of: page(source), initial: true) { _, page in offer(page) }
                .onDisappear { offer(nil) }
        }
    }

    // MARK: - Actions - Offering

    func page(_ source: BrowserPlatformPage?, isolated: Bool = BrowserLaunchEnvironment.current.requiresIsolation)
        -> Page?
    {
        guard let space = browser.shownSpace,
            HandoffAccess().permits(
                active: isActive, isPrivate: browser.isPrivateBrowsing, locked: access.isLocked(space),
                isolated: isolated),
            let tab = browser.shownTab, tab.surface == .webPage, let url = tab.url.flatMap(URL.init(address:)),
            ExternalWebLink.accepts(url)
        else { return nil }
        let link = browser.core.linkToCopy(url, title: tab.title)
        guard let clean = link.url, ExternalWebLink.accepts(clean) else { return nil }
        let ready = source.flatMap { page in
            page.corePage.state?.tabID == tab.id && page.spaceID == space.id && page.profileID == space.profileID
                && !page.live.isLoading && page.live.failure == nil && page.live.documentURL == url
                ? page : nil
        }
        return Page(
            tabID: tab.id, url: url, link: link, title: tab.title, source: ready,
            document: ready?.committedNavigationCount ?? 0, playing: ready?.live.media.contains(.playing) == true)
    }

    private func offer(_ page: Page?) {
        stopObserving()
        stopObserving = {}
        capture?.cancel()
        capture = nil
        guard let page else {
            activity?.invalidate()
            activity = nil
            return
        }
        let offered = activity ?? NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        offered.webpageURL = page.link.url
        offered.title = page.title
        offered.isEligibleForHandoff = true
        offered.isEligibleForSearch = false
        offered.isEligibleForPublicIndexing = false
        offered.becomeCurrent()
        activity = offered
        guard let source = page.source else { return }
        stopObserving = source.observeHandoffMovement { update(page) }
        update(page)
    }

    /// Saving an activity is synchronous. Refresh it after movement settles, and during playback only.
    private func update(_ offered: Page) {
        capture?.cancel()
        capture = Task {
            guard let source = offered.source else { return }
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            while !Task.isCancelled, page(source) == offered {
                let value = try? await source.handoffProbe.evaluateJSON(PagePlace.captureScript(at: offered.url))
                guard !Task.isCancelled, page(source) == offered else { return }
                let rawPlace = PagePlace(captured: value)
                let place: PagePlace? =
                    if case .passage(let start, _) = rawPlace, SecretRedactor.redact(start) != start {
                        nil
                    } else {
                        rawPlace
                    }
                let address = offered.address(at: place)
                if activity?.webpageURL != address {
                    activity?.webpageURL = address
                    activity?.needsSave = true
                }
                guard offered.playing, case .moment = place else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    // MARK: - Actions - Continuing

    /// The receiving window may still be creating its page. Never jump in a different tab or a redirect.
    static func resume(
        _ reference: PageReference, in pages: BrowserPlatformPagePool, access: BrowserSpaceAccessController
    ) {
        guard let target = pages.browser.shownTabAssignment else { return }
        Task { [weak pages] in
            let deadline = ContinuousClock.now + .seconds(12)
            while let pages, ContinuousClock.now < deadline, pages.browser.shownTabAssignment == target,
                let space = pages.browser.shownSpace, !access.isLocked(space)
            {
                if let page = pages.activePage, page === pages.host.page(matching: target),
                    let url = page.live.documentURL, !page.live.isLoading
                {
                    guard page.live.failure == nil, reference.isPage(url) else { return }
                    _ = try? await page.handoffProbe.show(reference.place)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }
}
