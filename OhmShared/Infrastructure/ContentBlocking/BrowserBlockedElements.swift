import Foundation

/// What the person hid on one page's site, and showing it again: the core
/// drops the rules from the person's filters, and the page shows what they
/// hid at once. What the page loaded already hidden shows only once the rules
/// without it are in force and the page loads again.
@MainActor
struct BrowserBlockedElements {
    // MARK: - Static Variables

    /// The longest the page waits for the rules without the site's before it
    /// reloads anyway.
    private static let settling: Duration = .seconds(10)
    private static let poll: Duration = .milliseconds(100)

    // MARK: - Variables

    let core: OhmKernel
    let pageURL: URL?

    /// Whether the person hid anything on the page's site.
    var exist: Bool {
        guard let address = webAddress else { return false }
        return (try? core.query(PageBlocksElements(pageURL: address))) ?? false
    }

    /// The selectors of what the person hid on the page's site, in the order
    /// hidden. Read as state, so a view follows the filters they come from.
    var selectors: [String] {
        _ = core.state.filterLists
        guard let address = webAddress else { return [] }
        return (try? core.query(BlockedElements(pageURL: address))) ?? []
    }

    private var webAddress: String? {
        guard let pageURL, pageURL.webScheme != nil else { return nil }
        return pageURL.absoluteString
    }

    // MARK: - Actions - Showing

    /// Shows what `selectors` hide on the site again, or everything the
    /// person hid there when nil. `filters` shows it in the page; when
    /// something in it was hidden as the page loaded, `refresh` puts the rules
    /// without it in force once the core has converted them, and `reload`
    /// shows the page anew. Answers whether anything was hidden there.
    @discardableResult
    func show(
        _ selectors: [String]? = nil, in filters: BrowserCosmeticFilterSession?, refresh: () async -> Void,
        reload: () -> Void
    ) async -> Bool {
        guard let address = webAddress else { return false }
        let previous = core.state.contentRuleLists
        let shown = selectors ?? self.selectors
        if let selectors {
            for selector in selectors {
                guard (try? core.send(UnblockElement(pageURL: address, selector: selector)))?.isEmpty == false else {
                    return false
                }
            }
        } else {
            guard (try? core.send(UnblockElements(pageURL: address)))?.isEmpty == false else { return false }
        }
        if await filters?.reveal(shown) == true { return true }
        let deadline = ContinuousClock.now + Self.settling
        while core.state.contentRuleLists == previous, ContinuousClock.now < deadline {
            try? await Task.sleep(for: Self.poll)
        }
        await refresh()
        reload()
        return true
    }
}
