import Foundation
import WebKit

@MainActor
enum BrowserVisitedLinkStyler {
    nonisolated private static let maximumVisitedURLCount = 5_000
    private static let contentWorld = WKContentWorld.ohm

    nonisolated static func supports(_ pageURL: URL) -> Bool {
        pageURL.webScheme != nil && pageURL.host() != nil
    }

    #if os(macOS)
        private final class ScannedDocument {
            weak var item: WKBackForwardListItem?
            let url: String

            init(item: WKBackForwardListItem?, url: String) {
                self.item = item
                self.url = url
            }

            func matches(item: WKBackForwardListItem?, url: String) -> Bool {
                guard let current = item, let previous = self.item else { return false }
                return previous === current && self.url == url
            }
        }

        private static let lastScannedDocument = NSMapTable<WKWebView, ScannedDocument>.weakToStrongObjects()
        /// Each Space's visited links, which all its pages color by, so a new tab doesn't fill a store of its own.
        private static var stores: [UUID: NSObject] = [:]
        private static var warningPressureSource: (any DispatchSourceMemoryPressure)?

        private static func installWarningPressureObserverIfNeeded() {
            guard warningPressureSource == nil else { return }
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning], queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { relieveMemoryPressure() }
            }
            warningPressureSource = source
            source.resume()
        }

        /// Has a page opened in `spaceID` color links by what that Space's other pages know.
        static func share(in spaceID: UUID, _ configuration: WKWebViewConfiguration) {
            guard configuration.responds(to: BrowserNativeVisitedLinkStore.setStoreSelector) else { return }
            if let store = stores[spaceID] {
                configuration.perform(BrowserNativeVisitedLinkStore.setStoreSelector, with: store)
            } else {
                stores[spaceID] = BrowserNativeVisitedLinkStore(configuration: configuration)?.store
            }
        }

        /// Releases the visited-link store retained for a deleted Space.
        static func remove(spaceID: UUID) {
            stores.removeValue(forKey: spaceID)
        }

        /// Drops cached visited-link tracking tables on warning or critical memory pressure.
        static func relieveMemoryPressure() {
            lastScannedDocument.removeAllObjects()
            BrowserNativeVisitedLinkStore.relieveMemoryPressure()
        }
    #endif

    /// Adds what `history` has that the page's store lacks, and empties the
    /// store first when something left the history. This runs at every visit.
    static func apply(
        history: [HistoryEntryState],
        to webView: WKWebView
    ) async {
        guard let pageURL = webView.url, supports(pageURL) else { return }
        #if os(macOS)
            installWarningPressureObserverIfNeeded()
            guard let store = BrowserNativeVisitedLinkStore(configuration: webView.configuration) else { return }
            let known = store.known
            if history.isEmpty {
                if !known.addresses.isEmpty || !known.normalized.isEmpty || known.lastHistoryCount != 0 {
                    store.removeAll()
                    known.reset()
                }
                return
            }
            let prefixCount = min(history.count, maximumVisitedURLCount)
            let headURL = history[0].url
            let tailIndex = prefixCount - 1
            let tailURL = history[tailIndex].url
            let delta = history.count - known.lastHistoryCount
            var storeReset = false
            let new: [String]
            if delta == 0, known.lastHistoryCount > 0, headURL == known.lastHeadURL, tailURL == known.lastTailURL {
                new = []
            } else if delta > 0, delta <= 64, let lastHeadURL = known.lastHeadURL,
                let lastTailURL = known.lastTailURL, known.lastTailIndex >= 0,
                delta < history.count, history[delta].url == lastHeadURL,
                (known.lastTailIndex + delta) < history.count,
                history[known.lastTailIndex + delta].url == lastTailURL
            {
                new = history[0..<min(delta, prefixCount)].map(\.url).filter { known.addresses.insert($0).inserted }
            } else if delta > 0, delta <= 64, let lastHeadURL = known.lastHeadURL,
                let lastTailURL = known.lastTailURL, known.lastTailIndex >= 0,
                headURL == lastHeadURL, known.lastTailIndex < history.count,
                history[known.lastTailIndex].url == lastTailURL,
                known.lastTailIndex + 1 <= prefixCount
            {
                new = history[(known.lastTailIndex + 1)..<prefixCount].map(\.url).filter {
                    known.addresses.insert($0).inserted
                }
            } else {
                let addresses = history.prefix(maximumVisitedURLCount).map(\.url)
                let gone = known.addresses.subtracting(addresses)
                if !gone.isEmpty, !gone.isSubset(of: history.dropFirst(maximumVisitedURLCount).map(\.url)) {
                    store.removeAll()
                    known.reset()
                    storeReset = true
                }
                new = addresses.filter { known.addresses.insert($0).inserted }
            }
            known.lastHistoryCount = history.count
            known.lastHeadURL = headURL
            known.lastTailURL = tailURL
            known.lastTailIndex = tailIndex
            if !new.isEmpty {
                // The core names the address history keeps for each, and none
                // for one it does not keep, such as a local file, in one call.
                let kept = ((try? OhmKernel.answer(HistoryAddresses(addresses: new)))?.normalized ?? []).compactMap(
                    \.self)
                known.normalized.formUnion(kept)
                store.add(kept.compactMap(URL.init(string:)))
            }
            guard !known.normalized.isEmpty else { return }
            guard !webView.isHiddenOrHasHiddenAncestor, webView.window?.isVisible != false else { return }
            let currentItem = webView.backForwardList.currentItem
            let currentURL = pageURL.absoluteString
            if new.isEmpty, !storeReset,
                let lastScan = lastScannedDocument.object(forKey: webView),
                lastScan.matches(item: currentItem, url: currentURL)
            {
                return
            }
            lastScannedDocument.setObject(ScannedDocument(item: currentItem, url: currentURL), forKey: webView)
            let variants =
                (try? await webView.callAsyncJavaScript(
                    pageURLVariantScript, arguments: [:], in: nil, contentWorld: contentWorld)) as? [[String]]
            store.add(
                (variants ?? []).filter { known.normalized.contains($0[1]) }.compactMap { URL(string: $0[0]) })
        #endif
    }

    #if os(macOS)
        // A test hook: Debug builds, and CI's Release test build, which alone passes OHM_TEST_FIXTURES.
        #if DEBUG || OHM_TEST_FIXTURES
            static func containsVisitedURL(_ url: URL, in webView: WKWebView) -> Bool {
                BrowserNativeVisitedLinkStore(configuration: webView.configuration)?.contains(url) == true
            }
        #endif

        /// The page's links that lead somewhere other than they say, each with where that is. WebKit colors a link
        /// by exactly what it says, so one to a part of a page read before, or through Google, needs naming.
        private static let pageURLVariantScript = #"""
            const normalized = (rawValue) => {
              try {
                const url = new URL(rawValue, document.baseURI);
                const labels = url.hostname.toLowerCase().split('.');
                const googleIndex = labels.lastIndexOf('google');
                const googlePrefix = labels.slice(0, googleIndex);
                const googleSuffixCount = labels.length - googleIndex - 1;
                const isGoogleRedirect = googleIndex >= 0
                  && (googlePrefix.length === 0
                    || googlePrefix.every((label) => label === 'www'))
                  && googleSuffixCount >= 1
                  && googleSuffixCount <= 2
                  && url.pathname === '/url';
                if (isGoogleRedirect) {
                  const destination = url.searchParams.get('q') || url.searchParams.get('url');
                  if (destination) return normalized(destination);
                }
                if (url.protocol !== 'http:' && url.protocol !== 'https:') return null;
                url.hash = '';
                return url.href;
              } catch (_) {
                return null;
              }
            };

            return Array.from(document.querySelectorAll('a[href*="#"], a[href*="google."], a[href^="/url?"]'))
              .map((link) => [link.href, normalized(link.href)])
              .filter(([source, destination]) => destination && destination !== source);
            """#
    #endif
}

#if os(macOS)
    /// Runtime access to WebKit's native visited-link store.
    ///
    /// WKWebView does not publish this browser-facing facility. Ohm's directly
    /// distributed macOS app already resolves WebKit browser SPI defensively;
    /// keeping it out of the iOS build preserves App Store compatibility there.
    @MainActor
    private struct BrowserNativeVisitedLinkStore {
        private typealias ContainsVisitedLink =
            @convention(c) (
                AnyObject,
                Selector,
                NSURL
            ) -> Bool

        /// What a store was given: history's addresses, and what history keeps for them.
        final class Known {
            var addresses: Set<String> = []
            var normalized: Set<String> = []
            var lastHistoryCount = 0
            var lastHeadURL: String?
            var lastTailURL: String?
            var lastTailIndex = -1

            func reset() {
                addresses.removeAll()
                normalized.removeAll()
                lastHistoryCount = 0
                lastHeadURL = nil
                lastTailURL = nil
                lastTailIndex = -1
            }
        }

        private static let known = NSMapTable<NSObject, Known>.weakToStrongObjects()

        static func relieveMemoryPressure() {
            let enumerator = known.keyEnumerator()
            while let store = enumerator.nextObject() as? NSObject {
                if store.responds(to: removeAllSelector) {
                    store.perform(removeAllSelector)
                }
            }
            known.removeAllObjects()
        }
        static let setStoreSelector = NSSelectorFromString("_setVisitedLinkStore:")
        private static let storeSelector = NSSelectorFromString("_visitedLinkStore")
        private static let addSelector = NSSelectorFromString("addVisitedLinkWithURL:")
        private static let containsSelector = NSSelectorFromString("containsVisitedLinkWithURL:")
        private static let removeAllSelector = NSSelectorFromString("removeAll")

        let store: NSObject

        var known: Known {
            if let known = Self.known.object(forKey: store) { return known }
            let known = Known()
            Self.known.setObject(known, forKey: store)
            return known
        }

        init?(configuration: WKWebViewConfiguration) {
            guard configuration.responds(to: Self.storeSelector),
                let store = configuration.perform(Self.storeSelector)?.takeUnretainedValue()
                    as? NSObject,
                store.responds(to: Self.addSelector),
                store.responds(to: Self.containsSelector),
                store.responds(to: Self.removeAllSelector)
            else { return nil }
            self.store = store
        }

        func removeAll() {
            store.perform(Self.removeAllSelector)
        }

        func add(_ urls: [URL]) {
            for url in urls {
                store.perform(Self.addSelector, with: url as NSURL)
            }
        }

        func contains(_ url: URL) -> Bool {
            let implementation = store.method(for: Self.containsSelector)
            let contains = unsafeBitCast(implementation, to: ContainsVisitedLink.self)
            return contains(store, Self.containsSelector, url as NSURL)
        }
    }
#endif
