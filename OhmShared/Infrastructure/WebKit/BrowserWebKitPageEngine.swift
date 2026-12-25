import Foundation
import Observation
import WebKit

/// The same WebKit port serves desktop and mobile. Supplemental same-document
/// history stays with its engine rather than leaking WKBackForwardListItem to UI.
@Observable @MainActor
final class BrowserWebKitPageEngine: BrowserPageEngine {
    // MARK: - Static Variables

    private static let appInitiatedRedirectWindow: TimeInterval = 5.0

    // MARK: - Types

    private struct AppInitiatedWebNavigation {
        var url: URL
        let recordedAt: TimeInterval
        var navigationID: ObjectIdentifier?
    }

    // MARK: - Variables

    let registration = BrowserEngineRegistration.webKit
    let webView: WKWebView
    var history = BrowserPageNavigationHistory()
    var nativeView: BrowserEngineView { webView }
    /// WebKit reports its native video presentation only to the UI delegate,
    /// which covers PiP entered from its own controls and cross-origin frames.
    /// The page that owns the delegate forwards the callback here.
    @ObservationIgnored var hasVideoInPictureInPicture = false
    /// What media the page ran when WebKit last answered, which the page's
    /// snapshot reports.
    @ObservationIgnored private(set) var knownMediaActivity: PageMediaActivity = []
    @ObservationIgnored private var stagedRequest: URLRequest?
    /// Whether the web view runs `WebKitRestoredTraversalBridge`, which it
    /// takes on the first restore of saved history and removes once it leaves.
    @ObservationIgnored private var runsRestoredTraversalBridge = false
    /// Restored items the traversal bridge applies to; empty once left.
    @ObservationIgnored private var restoredTraversalEntries: Set<ObjectIdentifier> = []
    /// Recent app-initiated web load URL, kept briefly so same-site redirects
    /// (such as `youtube.com` -> `www.youtube.com`) keep download protection
    /// without widening `file:` scheme authorization.
    @ObservationIgnored private var appInitiatedWebNavigation: AppInitiatedWebNavigation?
    /// Whether the current history restore should trigger a fresh reload once
    /// its restored entry commits, so unloaded tabs refresh cached content.
    @ObservationIgnored private var reloadsAfterRestore = false
    #if os(macOS)
        @ObservationIgnored private var closeCompletion: (@MainActor (Bool) -> Void)?
        @ObservationIgnored private var closeTimeout: Task<Void, Never>?
        /// The last picture of a page moving to another engine, while it is
        /// taken.
        @ObservationIgnored var finalPicture: Task<Void, Never>?
    #endif

    /// The binding's page this port serves, which stages links through the
    /// core.
    @ObservationIgnored weak var enginePage: WebKitEnginePage?

    @ObservationIgnored private weak var synchronizedItem: WKBackForwardListItem?

    var currentURL: URL? { webView.url }

    /// The page's history as the core keeps it, brought up to date with
    /// WebKit's own list first.
    var reportedHistory: (entries: [PageHistoryEntry], current: Int)? {
        history.synchronize(with: webView.backForwardList)
        synchronizedItem = webView.backForwardList.currentItem
        return history.reported
    }

    // MARK: - Initializers

    init(webView: WKWebView) { self.webView = webView }

    // MARK: - Actions - Staging

    /// The link the core staged as the page's first load, through the
    /// binding, which its first load of that address replays.
    func stageNavigation(_ navigation: BrowserEngineNavigation, expecting url: URL) -> Bool {
        enginePage?.stage(navigation, expecting: url) ?? false
    }

    /// Keeps `request` as the page's first load, while the page has loaded
    /// nothing and keeps no other; false otherwise.
    func stage(_ request: URLRequest) -> Bool {
        guard stagedRequest == nil, webView.url == nil else { return false }
        stagedRequest = request
        return true
    }

    // MARK: - Actions - Restoration

    /// WebKit's own history of the page, once a document committed; a web
    /// view that never loaded has nothing worth keeping.
    func savedHistory() -> Data? {
        guard webView.backForwardList.currentItem != nil else { return nil }
        return webView.interactionState as? Data
    }

    /// Restores history `savedHistory()` kept; false when WebKit dropped it,
    /// which leaves the web view with no current entry.
    func restoreHistory(_ state: Data) -> Bool {
        // Supplements describe the list being replaced.
        history = BrowserPageNavigationHistory()
        // A page restored from saved history misses WebKit's navigate event
        // on moves back to its restored entries; the bridge replays them.
        if enginePage?.ownsUserContentController != false, !runsRestoredTraversalBridge {
            runsRestoredTraversalBridge = true
            WebKitRestoredTraversalBridge.install(in: webView.configuration.userContentController)
        }
        webView.interactionState = state
        let list = webView.backForwardList
        guard let current = list.currentItem else {
            removeRestoredTraversalBridge()
            return false
        }
        restoredTraversalEntries = Set((list.backList + [current] + list.forwardList).map(ObjectIdentifier.init))
        // WebKit restores interactionState from cache and drops a reload asked
        // before the restored entry commits, so wait for commit to refresh it.
        synchronizedItem = nil
        synchronizeHistory()
        reloadsAfterRestore = true
        return true
    }

    /// Removes the restored traversal bridge once the tab commits a document
    /// outside the history restored from saved session state.
    func documentDidCommit(for navigation: WKNavigation? = nil) {
        clearAppInitiatedRedirect(for: navigation)
        guard runsRestoredTraversalBridge else { return }
        if let current = webView.backForwardList.currentItem,
            restoredTraversalEntries.contains(ObjectIdentifier(current))
        {
            return
        }
        removeRestoredTraversalBridge()
    }

    private func removeRestoredTraversalBridge() {
        guard runsRestoredTraversalBridge else { return }
        runsRestoredTraversalBridge = false
        restoredTraversalEntries.removeAll()
        guard enginePage?.ownsUserContentController != false else { return }
        WebKitRestoredTraversalBridge.remove(from: webView.configuration.userContentController)
    }

    // MARK: - Actions - Redirects

    /// Records a web-scheme app-initiated navigation for short-window redirect
    /// download protection. Non-web schemes such as `file:` are ignored.
    func recordAppInitiatedWebNavigation(_ url: URL) {
        guard url.webScheme != nil else { return }
        appInitiatedWebNavigation = AppInitiatedWebNavigation(
            url: url,
            recordedAt: ProcessInfo.processInfo.systemUptime,
            navigationID: nil
        )
    }

    /// Associates a pending app-initiated redirect window with its `WKNavigation`
    /// so a stale failure cannot clear a newer navigation's state.
    func bindAppInitiatedNavigation(_ navigation: WKNavigation?) {
        guard let navigation, var pending = appInitiatedWebNavigation, pending.navigationID == nil else { return }
        pending.navigationID = ObjectIdentifier(navigation)
        appInitiatedWebNavigation = pending
    }

    /// Extends active same-site redirect tracking when the server redirects.
    func recordAppInitiatedRedirect(_ url: URL, for navigation: WKNavigation? = nil) {
        guard var pending = appInitiatedWebNavigation,
            ProcessInfo.processInfo.systemUptime - pending.recordedAt <= Self.appInitiatedRedirectWindow,
            BrowserNavigationDecision.sameRegistrableSite(url, as: pending.url)
        else { return }
        if let navigation {
            let id = ObjectIdentifier(navigation)
            if let pendingID = pending.navigationID, pendingID != id { return }
            pending.navigationID = id
        }
        pending.url = url
        appInitiatedWebNavigation = pending
    }

    /// True when `url` is a same-site web redirect from a recent app-initiated
    /// load.
    func matchesAppInitiatedRedirect(_ url: URL) -> Bool {
        guard let pending = appInitiatedWebNavigation else { return false }
        guard ProcessInfo.processInfo.systemUptime - pending.recordedAt <= Self.appInitiatedRedirectWindow else {
            appInitiatedWebNavigation = nil
            return false
        }
        return BrowserNavigationDecision.sameRegistrableSite(url, as: pending.url)
    }

    /// Clears app-initiated redirect tracking unconditionally when `navigation`
    /// is nil, or only when it matches the tracked navigation identity.
    func clearAppInitiatedRedirect(for navigation: WKNavigation? = nil) {
        guard let navigation else {
            appInitiatedWebNavigation = nil
            return
        }
        guard appInitiatedWebNavigation?.navigationID == ObjectIdentifier(navigation) else { return }
        appInitiatedWebNavigation = nil
    }

    // MARK: - Actions - Restored requests

    /// Skips the post-restore reload when the restored entry would repost form
    /// data.
    func noteRestoredRequest(_ request: URLRequest) {
        guard reloadsAfterRestore else { return }
        if request.httpMethod?.uppercased() == "POST" {
            reloadsAfterRestore = false
        }
    }

    /// Skips the post-restore reload when WebKit already fetched fresh content
    /// or the restored entry is not an HTTP response.
    func noteRestoredResponse(_ response: URLResponse) {
        guard reloadsAfterRestore else { return }
        guard let http = response as? HTTPURLResponse else {
            reloadsAfterRestore = false
            return
        }
        let cacheControl = (http.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased()
        let pragma = (http.value(forHTTPHeaderField: "Pragma") ?? "").lowercased()
        if cacheControl.contains("no-store")
            || cacheControl.contains("no-cache")
            || cacheControl.contains("max-age=0")
            || pragma.contains("no-cache")
        {
            reloadsAfterRestore = false
        }
    }

    /// Starts the fresh reload after a cached history restore commits, keeping
    /// the restored back/forward list intact.
    func reloadAfterRestoreIfNeeded() -> WKNavigation? {
        guard reloadsAfterRestore else { return nil }
        reloadsAfterRestore = false
        return webView.reload()
    }

    /// Drops any pending post-restore reload when a restored navigation fails
    /// or another navigation replaces it.
    func cancelPendingRestoreReload() {
        reloadsAfterRestore = false
    }

    // MARK: - Actions - Navigation

    /// Keep intermediate arrivals even when several occur in a single turn.
    /// Only a changed list needs a new report at the end of that turn.
    @discardableResult
    func synchronizeHistory() -> URL? {
        let list = webView.backForwardList
        let back = history.backItems
        let forward = history.forwardItems
        history.synchronize(with: list)
        if list.currentItem !== synchronizedItem || !back.elementsEqual(history.backItems, by: ===)
            || !forward.elementsEqual(history.forwardItems, by: ===)
        {
            synchronizedItem = list.currentItem
            (enginePage?.host as? BrowserPlatformPage)?.navigationReporter?.historyChanged()
        }
        return list.currentItem?.url
    }

    func load(_ request: URLRequest) {
        reloadsAfterRestore = false
        if let staged = stagedRequest {
            stagedRequest = nil
            if staged.url == request.url {
                webView.load(staged)
                return
            }
        }
        // A local document needs an explicit read-access root before WebKit will
        // give the document its own file origin; an ordinary request would load
        // the page without its stylesheets, scripts or images. The folder holding
        // the file is that root, which is what a saved page's resources sit in.
        if let url = request.url, ExternalLocalDocument.accepts(url) {
            let folder = URL(filePath: url.path(percentEncoded: false)).deletingLastPathComponent()
            webView.loadFileURL(url, allowingReadAccessTo: folder)
            return
        }
        webView.load(request)
    }
    /// Shows the history entry `entryID` names, as WebKit keeps it; false
    /// when the page no longer keeps it.
    func goToHistoryEntry(_ entryID: UUID) -> Bool {
        reloadsAfterRestore = false
        history.synchronize(with: webView.backForwardList)
        guard let item = history.item(entryID) else { return false }
        // WebKit starts nothing for an item it no longer keeps.
        return webView.go(to: item) != nil
    }
    func reload(bypassingCache: Bool) {
        if bypassingCache { webView.reloadFromOrigin() } else { webView.reload() }
    }

    // MARK: - Actions - Media

    func mediaActivity() async -> PageMediaActivity? {
        let state = await withCheckedContinuation { continuation in
            webView.requestMediaPlaybackState { continuation.resume(returning: $0) }
        }
        var activity: PageMediaActivity = []
        if state == .playing { activity.insert(.playing) }
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none {
            activity.insert(.capturing)
        }
        if hasVideoInPictureInPicture { activity.insert(.pictureInPicture) }
        return activity
    }

    /// Asks WebKit what media the page runs now, and answers whether that
    /// differs from what it said before.
    func refreshMediaActivity() async -> Bool {
        guard let activity = await mediaActivity(), activity != knownMediaActivity else { return false }
        knownMediaActivity = activity
        return true
    }
    #if os(macOS)
        // MARK: - Actions - Closing

        /// Asks the page's beforeunload handlers whether it may close. WebKit runs
        /// them for an embedder close only through `_tryClose`, which answers
        /// immediately when no document in the process needs the event, and
        /// otherwise ends in `webViewDidClose` or a beforeunload panel the person
        /// can decline. Approval leaves the page alive; the caller releases it.
        func prepareToClose(completion: @escaping @MainActor (Bool) -> Void) {
            let selector = NSSelectorFromString("_tryClose")
            guard closeCompletion == nil else {
                completion(false)
                return
            }
            guard webView.responds(to: selector) else {
                completion(true)
                return
            }
            typealias TryClose = @convention(c) (AnyObject, Selector) -> Bool
            let tryClose = unsafeBitCast(webView.method(for: selector), to: TryClose.self)
            if tryClose(webView, selector) {
                completion(true)
                return
            }
            closeCompletion = completion
            scheduleCloseTimeout()
        }

        /// Closes WebKit's page once its owner has let it go, so nothing loads,
        /// commits or plays in it again, whoever still holds the web view. A page
        /// left open keeps running its scripts, and WebKit commits a navigation
        /// to another site in a new process; a web view whose last release lands
        /// during that commit crashes WebKit. WebKit empties the page's history
        /// as it closes, and the core reads that history as the page ends, so the
        /// close waits for the next turn. It holds the web view until the close
        /// returns, so the last release always comes after it. It also waits
        /// for `finalPicture`, which a closed page could no longer give.
        func retire() {
            let webView = webView
            let finalPicture = finalPicture
            Task { @MainActor in
                await finalPicture?.value
                let selector = NSSelectorFromString("_close")
                guard webView.responds(to: selector) else { return }
                typealias Close = @convention(c) (AnyObject, Selector) -> Void
                unsafeBitCast(webView.method(for: selector), to: Close.self)(webView, selector)
            }
        }

        /// The person is deciding; a prompt has no time limit.
        func beforeUnloadPanelWillAppear() { closeTimeout?.cancel() }

        /// Staying ends the close here: WebKit sends nothing more. Leaving still
        /// waits for WebKit's close callback.
        func beforeUnloadPanelDidFinish(leaving: Bool) {
            guard closeCompletion != nil else { return }
            if leaving { scheduleCloseTimeout() } else { finishClose(false) }
        }

        /// Returns true when the callback answers this port's own close request,
        /// so it must not be treated as the page calling `window.close()`.
        func webViewDidClose() -> Bool {
            guard closeCompletion != nil else { return false }
            finishClose(true)
            return true
        }

        // WebKit already closes after its own short timeout when the web process
        // does not answer; this only guards against a callback that never comes.
        private func scheduleCloseTimeout() {
            closeTimeout?.cancel()
            closeTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                self?.finishClose(true)
            }
        }

        private func finishClose(_ allowed: Bool) {
            closeTimeout?.cancel()
            closeTimeout = nil
            let completion = closeCompletion
            closeCompletion = nil
            completion?(allowed)
        }
    #endif

}
