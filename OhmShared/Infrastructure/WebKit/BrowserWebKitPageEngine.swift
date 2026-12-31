import Foundation
import Observation
import WebKit

/// The same WebKit port serves desktop and mobile. Supplemental same-document
/// history stays with its engine rather than leaking WKBackForwardListItem to UI.
@Observable @MainActor
final class BrowserWebKitPageEngine: BrowserPageEngine {
    // MARK: - Types

    /// Why the document the page is heading to loads again once it commits.
    private enum CommitReload {
        /// A history restore brings it back from the cache, so an unloaded tab
        /// refreshes, unless its response turns out fresh.
        case restored
        /// What blocks on its site changed after WebKit asked for it, when
        /// WebKit had already settled what its rules hide in it. A redirect or
        /// another change may leave it nothing to follow by the time it
        /// commits, which `stillApplies` says.
        case blockingChanged(stillApplies: @MainActor () -> Bool)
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
    /// The web address Ohm last opened here with cookies, and WebKit's
    /// navigation to it, until its page commits.
    @ObservationIgnored private(set) var opening: (navigation: WKNavigation, request: URLRequest)?
    /// WebKit's navigation that started an opening again.
    @ObservationIgnored private(set) var reopened: WKNavigation?
    /// Whether the web view runs `WebKitRestoredTraversalBridge`, which it
    /// takes on the first restore of saved history and removes once it leaves.
    @ObservationIgnored private var runsRestoredTraversalBridge = false
    /// Restored items the traversal bridge applies to; empty once left.
    @ObservationIgnored private var restoredTraversalEntries: Set<ObjectIdentifier> = []
    /// Why the page loads again at its next commit, when it does.
    @ObservationIgnored private var commitReload: CommitReload?
    /// Whether the document the page last headed to answers a form, which
    /// loading it again would send twice.
    @ObservationIgnored private var sendsForm = false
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
        if !runsRestoredTraversalBridge {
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
        commitReload = .restored
        return true
    }

    /// Ends the opening, and removes the restored traversal bridge once the tab
    /// commits a document outside the history restored from saved session state.
    func documentDidCommit() {
        opening = nil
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
        WebKitRestoredTraversalBridge.remove(from: webView.configuration.userContentController)
    }

    // MARK: - Actions - Restored requests

    /// Notes the main frame's `request`, and skips the reload at its commit
    /// when that would repost form data.
    func noteRequest(_ request: URLRequest) {
        sendsForm = request.httpMethod?.uppercased() == "POST"
        if sendsForm { commitReload = nil }
    }

    /// Skips the post-restore reload when WebKit already fetched fresh content
    /// or the restored entry is not an HTTP response.
    func noteRestoredResponse(_ response: URLResponse) {
        guard case .restored = commitReload else { return }
        guard let http = response as? HTTPURLResponse else {
            commitReload = nil
            return
        }
        let cacheControl = (http.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased()
        let pragma = (http.value(forHTTPHeaderField: "Pragma") ?? "").lowercased()
        if cacheControl.contains("no-store")
            || cacheControl.contains("no-cache")
            || cacheControl.contains("max-age=0")
            || pragma.contains("no-cache")
        {
            commitReload = nil
        }
    }

    /// Has the document the page is heading to load again once it commits,
    /// since what blocks on its site changed, if `stillApplies` then. One that
    /// answers a form stays.
    func reloadOnCommit(if stillApplies: @escaping @MainActor () -> Bool) {
        guard !sendsForm else { return }
        commitReload = .blockingChanged(stillApplies: stillApplies)
    }

    /// Starts the reload the committed document waits for, keeping a restored
    /// back/forward list intact.
    func reloadOnCommitIfNeeded() -> WKNavigation? {
        guard let reload = commitReload else { return nil }
        commitReload = nil
        if case .blockingChanged(let stillApplies) = reload, !stillApplies() { return nil }
        return webView.reload()
    }

    /// Drops any reload waiting for a commit when the navigation fails or
    /// another replaces it.
    func cancelReloadOnCommit() {
        commitReload = nil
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
        commitReload = nil
        if let staged = stagedRequest {
            stagedRequest = nil
            if staged.url == request.url { return open(staged) }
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
        open(request)
    }
    private func open(_ request: URLRequest) {
        let keepsCookies = request.httpShouldHandleCookies && request.url?.webScheme != nil
        let navigation = webView.load(request)
        opening = keepsCookies && request.httpMethod == "GET" ? navigation.map { ($0, request) } : nil
    }
    /// Starts the opening again from the network, whose answer replaces the
    /// redirect WebKit kept.
    func reopen() -> WKNavigation? {
        guard var request = opening?.request else { return nil }
        opening = nil
        request.cachePolicy = .reloadIgnoringLocalCacheData
        reopened = webView.load(request)
        return reopened
    }
    /// Shows the history entry `entryID` names, as WebKit keeps it; false
    /// when the page no longer keeps it.
    func goToHistoryEntry(_ entryID: UUID) -> Bool {
        commitReload = nil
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
