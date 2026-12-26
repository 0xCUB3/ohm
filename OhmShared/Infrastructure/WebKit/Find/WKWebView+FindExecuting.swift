import WebKit

/// WebKit's public find tells only whether it found a match. On a Mac its own find also counts the matches and marks
/// them all, so Ohm asks that one while WebKit still has it.
extension WKWebView: BrowserFindExecuting {
    func performFind(
        _ query: String,
        configuration: BrowserFindConfiguration,
        completion: @escaping @MainActor (BrowserFindResult) -> Void
    ) {
        #if os(macOS)
            if let finder = WebKitCountingFind.of(self) {
                finder.performFind(query, configuration: configuration, completion: completion)
                return
            }
        #endif
        let native = WKFindConfiguration()
        native.backwards = configuration.backwards
        native.caseSensitive = configuration.caseSensitive
        native.wraps = true
        let effectiveQuery = query.isEmpty ? "\u{FFFF}" : query
        find(effectiveQuery, configuration: native) { result in
            completion(BrowserFindResult(matchFound: query.isEmpty ? false : result.matchFound))
        }
    }
}

#if os(macOS)
    /// Finds through WebKit's private find, which tells its delegate how many matches the page holds and which of them
    /// it selected.
    ///
    /// WebKit numbers a match by counting its own steps, never by looking where the match is. The number is right only
    /// when the steps began at the top of the page and nothing moved the selection since. So a new query starts over
    /// from the top, and a search that goes on from anywhere else has a total and no number.
    @MainActor
    final class WebKitCountingFind: NSObject, BrowserFindExecuting {
        // MARK: - Types

        private typealias FindString = @convention(c) (AnyObject, Selector, NSString, UInt, UInt) -> Void

        /// WebKit's `_WKFindOptions`.
        private struct Options: OptionSet {
            let rawValue: UInt

            static let caseInsensitive = Options(rawValue: 1 << 0)
            static let backwards = Options(rawValue: 1 << 3)
            static let wrapAround = Options(rawValue: 1 << 4)
            static let showOverlay = Options(rawValue: 1 << 5)
            static let showFindIndicator = Options(rawValue: 1 << 6)
            static let showHighlight = Options(rawValue: 1 << 7)
            static let determineMatchIndex = Options(rawValue: 1 << 9)
        }

        /// Where a search goes on from.
        private enum Origin: String {
            /// The match the last search of the same query left selected.
            case lastMatch
            /// The top of the page.
            case top
            /// Text the person selected, or a frame whose selection is out of reach.
            case elsewhere
        }

        private struct Search {
            let query: String
            let numbersMatches: Bool
            let completion: @MainActor (BrowserFindResult) -> Void
        }

        // MARK: - Static Variables

        /// The most matches counted. A page with more reports one more than this.
        static let maximumMatches = 1_000

        private static var finderKey: UInt8 = 0
        private static let findSelector = NSSelectorFromString("_findString:options:maxCount:")
        private static let setDelegateSelector = NSSelectorFromString("_setFindDelegate:")
        private static let hideSelector = NSSelectorFromString("_hideFindUI")

        /// Tells where a search for `query` goes on from, and clears the selection when that is the top. A search for
        /// text the person selected goes on from it, as after Use Selection for Find.
        private static let locate = """
            const selection = getSelection(), held = globalThis.ohmFind;
            const place = [selection.anchorNode, selection.anchorOffset, selection.focusNode, selection.focusOffset];
            if (held?.query === query)
              return held.place.every((value, index) => value === place[index]) ? 'lastMatch' : 'elsewhere';
            const isInFrame = held && found && selection.type === 'None';
            if (isInFrame || selection.toString().trim().toLowerCase() === query.toLowerCase()) return 'elsewhere';
            selection.removeAllRanges();
            return 'top';
            """

        private static let hold = """
            const selection = getSelection();
            globalThis.ohmFind = { query, place:
              [selection.anchorNode, selection.anchorOffset, selection.focusNode, selection.focusOffset] };
            """

        private static let clear = "getSelection().removeAllRanges(); globalThis.ohmFind = undefined;"

        // MARK: - Variables

        private unowned let webView: WKWebView
        private let findString: FindString
        /// What WebKit has yet to answer, in the order it was asked.
        private var searches: [Search] = []
        private var generation: UInt64 = 0
        private var foundLast = false
        private var numbersMatches = false

        // MARK: - Initializers

        private init?(webView: WKWebView) {
            guard webView.responds(to: Self.findSelector), webView.responds(to: Self.setDelegateSelector),
                webView.responds(to: Self.hideSelector)
            else { return nil }
            self.webView = webView
            findString = unsafeBitCast(webView.method(for: Self.findSelector), to: FindString.self)
            super.init()
            webView.perform(Self.setDelegateSelector, with: self)
        }

        // MARK: - Actions - Lookup

        /// The web view's own finder, which it keeps, or nil when its WebKit has no counting find.
        static func of(_ webView: WKWebView) -> WebKitCountingFind? {
            if let finder = objc_getAssociatedObject(webView, &finderKey) as? WebKitCountingFind { return finder }
            guard let finder = WebKitCountingFind(webView: webView) else { return nil }
            objc_setAssociatedObject(webView, &finderKey, finder, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return finder
        }

        // MARK: - Actions - Finding

        func performFind(
            _ query: String, configuration: BrowserFindConfiguration,
            completion: @escaping @MainActor (BrowserFindResult) -> Void
        ) {
            generation &+= 1
            let token = generation
            guard !query.isEmpty else {
                let cancelled = searches
                searches = []
                foundLast = false
                numbersMatches = false
                webView.callAsyncJavaScript(Self.clear, in: nil, in: .ohm)
                webView.perform(Self.hideSelector)
                for search in cancelled { search.completion(.notFound) }
                completion(.notFound)
                return
            }
            // WebKit answers scripts in order, so searches stay in the order they were asked.
            webView.callAsyncJavaScript(
                Self.locate, arguments: ["query": query, "found": foundLast], in: nil, in: .ohm
            ) { [weak self] result in
                guard let self else { return }
                guard self.generation == token else {
                    completion(.notFound)
                    return
                }
                guard case .success(let answer) = result,
                    let origin = (answer as? String).flatMap(Origin.init(rawValue:))
                else {
                    // The page's process is gone, and with it every answer still due.
                    let cancelled = searches
                    searches = []
                    for search in cancelled { search.completion(.unavailable) }
                    completion(.unavailable)
                    return
                }
                search(query, from: origin, configuration: configuration, completion: completion)
            }
        }

        private func search(
            _ query: String, from origin: Origin, configuration: BrowserFindConfiguration,
            completion: @escaping @MainActor (BrowserFindResult) -> Void
        ) {
            switch origin {
            case .lastMatch: break
            case .top:
                let cancelled = searches
                searches = []
                for search in cancelled { search.completion(.notFound) }
                webView.perform(Self.hideSelector)
                // WebKit numbers the last match as the first when the first step goes back.
                numbersMatches = !configuration.backwards
            case .elsewhere: numbersMatches = false
            }
            var options: Options = [
                .wrapAround, .showOverlay, .showFindIndicator, .showHighlight, .determineMatchIndex,
            ]
            if configuration.backwards { options.insert(.backwards) }
            if !configuration.caseSensitive { options.insert(.caseInsensitive) }
            searches.append(Search(query: query, numbersMatches: numbersMatches, completion: completion))
            findString(
                webView, Self.findSelector, query as NSString, options.rawValue, UInt(Self.maximumMatches))
            webView.callAsyncJavaScript(Self.hold, arguments: ["query": query], in: nil, in: .ohm)
        }

        // MARK: - Actions - Answers

        @objc(_webView:didFindMatches:forString:withMatchIndex:)
        private func webView(_ webView: WKWebView, didFind matches: UInt, for query: String, at index: Int) {
            guard !searches.isEmpty else {
                webView.perform(Self.hideSelector)
                return
            }
            foundLast = true
            let total = Int(clamping: min(matches, UInt(Self.maximumMatches + 1)))
            answer(query) { search in
                let isNumbered = search.numbersMatches && total <= Self.maximumMatches && (0..<total).contains(index)
                return BrowserFindResult(
                    matchFound: true, matches: BrowserFindMatches(active: isNumbered ? index + 1 : 0, total: total))
            }
        }

        @objc(_webView:didFailToFindString:)
        private func webView(_ webView: WKWebView, didFailToFind query: String) {
            guard !searches.isEmpty else { return }
            foundLast = false
            answer(query) { _ in .notFound }
        }

        /// Completes the search WebKit answered. One before it for other text lost its answer with the page's process.
        private func answer(_ query: String, with result: (Search) -> BrowserFindResult) {
            guard let index = searches.firstIndex(where: { $0.query == query }) else { return }
            let search = searches[index]
            searches.removeSubrange(...index)
            search.completion(result(search))
        }
    }
#endif
