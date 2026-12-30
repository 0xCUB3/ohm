import WebKit

/// Runs the content filter's scriptlets in a WebKit page's documents before
/// their own scripts: those that change what the page's scripts see in the
/// page's own world, and the others in a world of Ohm's own. A main-frame
/// navigation installs what the core answers for the site it goes to, in place
/// of the previous site's; a frame's adds what it answers for the frame's
/// host, which runs only in frames of that host. The page's site decides
/// whether Ohm blocks in any of them. Only a page that owns its user content
/// controller installs them; a popup shares its opener's, and only takes them
/// out for a site where Ohm blocks nothing.
@MainActor
final class BrowserPageScriptletSession {
    // MARK: - Types

    /// Captures the core filter state affecting a site's scriptlets so
    /// unchanged same-origin navigations skip `PageScriptlets` FFI.
    struct FilterVersion: Equatable {
        let revision: Int
        let blocks: Bool
    }

    // MARK: - Static Variables

    /// The world of the scriptlets the page's scripts cannot reach.
    static let isolatedWorld = WKContentWorld.world(name: "com.pauldavis.ohm.scriptlets")
    #if os(macOS)
        /// WebKit's private single-script removal selector avoids wiping and
        /// re-adding every other bridge script on cross-site navigations.
        private static let removeUserScriptSelector = NSSelectorFromString("_removeUserScript:")
    #endif

    // MARK: - Variables

    /// The scriptlets of a document, the second URL, in a page showing the
    /// site at the first.
    private let scriptlets: @MainActor (_ site: URL, _ document: URL) -> DocumentScriptlets
    /// Optional core filter version for skipping redundant `PageScriptlets`
    /// queries when origin and filter state match.
    private let filterVersion: (@MainActor (_ origin: SiteOrigin?) -> FilterVersion)?
    /// The page's site, once it navigates.
    private var site: URL?
    /// The origin whose main-frame scriptlets are currently installed.
    private var appliedOrigin: SiteOrigin?
    /// The filter version the currently installed main-frame scriptlets match.
    private var appliedFilterVersion: FilterVersion?
    /// What the main frame's document runs.
    private var installed: [WKUserScript] = []
    /// What the frames of each host the page has shown run.
    private var frames: [String: [WKUserScript]] = [:]

    // MARK: - Initializers

    init(
        filterVersion: (@MainActor (_ origin: SiteOrigin?) -> FilterVersion)? = nil,
        scriptlets: @escaping @MainActor (_ site: URL, _ document: URL) -> DocumentScriptlets
    ) {
        self.filterVersion = filterVersion
        self.scriptlets = scriptlets
    }

    /// The scriptlets of a page of `spaceID`, as `core` answers them.
    convenience init(core: OhmKernel, spaceID: UUID) {
        self.init(
            filterVersion: { origin in
                FilterVersion(
                    revision: core.state.cosmeticFilterRevision, blocks: core.state.blocksContent(on: origin))
            },
            scriptlets: { site, document in
                guard site.webScheme != nil, document.webScheme != nil else { return .none }
                let query = PageScriptlets(
                    spaceID: spaceID, siteURL: site.absoluteString, documentURL: document.absoluteString)
                return (try? core.query(query)) ?? .none
            }
        )
    }

    // MARK: - Actions - Navigation

    /// True when `url` shares the origin and filter state whose scriptlets are
    /// already applied, letting same-origin `.backForward` navigations skip FFI
    /// and controller mutations.
    func reuseIfSameOrigin(for url: URL) -> Bool {
        guard let origin = SiteOrigin(url: url), origin == appliedOrigin else { return false }
        if let filterVersion, filterVersion(origin) != appliedFilterVersion { return false }
        site = url
        return true
    }

    /// Gives a main-frame navigation to `url` the scriptlets of its site before
    /// the page loads it. The scripts already installed stay when the site's
    /// scriptlets are the same, as between two pages of one site.
    func navigating(to url: URL, in controller: WKUserContentController, reuseIfSameOrigin: Bool = false) {
        if reuseIfSameOrigin, self.reuseIfSameOrigin(for: url) { return }
        let origin = SiteOrigin(url: url)
        let currentVersion = filterVersion?(origin)
        site = url
        // Skip `PageScriptlets` FFI and `controller.userScripts` array copy
        // when origin and filter version are unchanged.
        if let origin, origin == appliedOrigin, let currentVersion, currentVersion == appliedFilterVersion {
            remove(frames.values.flatMap { $0 }, from: controller)
            frames = [:]
            return
        }
        appliedOrigin = origin
        appliedFilterVersion = currentVersion
        let wanted = scripts(scriptlets(url, url))
        // Compared byte for byte, as JavaScript compares source: Swift's own
        // equality holds a composed and a decomposed accent the same.
        let keeps = installed.elementsEqual(wanted) { $0.source.utf8.elementsEqual($1.source.utf8) }
        remove(frames.values.flatMap { $0 } + (keeps ? [] : installed), from: controller)
        frames = [:]
        guard !keeps else { return }
        installed = wanted
        installed.forEach(controller.addUserScript)
    }

    /// Gives a frame's navigation to `url` the scriptlets of its host before
    /// the frame loads it. They stay for the page's other frames of that host,
    /// until the page itself navigates.
    func navigatingFrame(to url: URL, in controller: WKUserContentController) {
        guard let site, let host = url.host()?.lowercased(), frames[host] == nil else { return }
        let added = scripts(scriptlets(site, url), onlyInFramesOf: host)
        frames[host] = added
        added.forEach(controller.addUserScript)
    }

    /// Installs or takes out the site's scriptlets once blocking turned on or
    /// off there, so the reload that follows starts with what it should. A new
    /// filter alone waits for the page's next navigation.
    func blockingMayHaveChanged(in controller: WKUserContentController) {
        guard let site, let appliedFilterVersion, let filterVersion,
            filterVersion(SiteOrigin(url: site)).blocks != appliedFilterVersion.blocks
        else { return }
        navigating(to: site, in: controller)
    }

    /// Takes every scriptlet out before a popup that shares `controller` loads
    /// `url`, where Ohm blocks nothing: its opener's would run there, even
    /// once the opener closed. The opener's next navigation installs its own.
    func popupNavigating(to url: URL, in controller: WKUserContentController) {
        guard let filterVersion, !filterVersion(SiteOrigin(url: url)).blocks, !installed.isEmpty || !frames.isEmpty
        else { return }
        remove(installed + frames.values.flatMap { $0 }, from: controller)
        installed = []
        frames = [:]
        appliedOrigin = nil
        appliedFilterVersion = nil
    }

    // MARK: - Actions - Scripts

    /// The user scripts that run `scriptlets` in the main frame, or in every
    /// frame of `host`.
    private func scripts(_ scriptlets: DocumentScriptlets, onlyInFramesOf host: String? = nil) -> [WKUserScript] {
        [(scriptlets.page, WKContentWorld.page), (scriptlets.isolated, Self.isolatedWorld)]
            .filter { !$0.0.isEmpty }
            .map { source, world in
                // A URL's host holds nothing that ends a JavaScript string.
                let source = host.map { "if (self !== top && location.hostname === '\($0)') {\n\(source)}\n" } ?? source
                return WKUserScript(
                    source: source, injectionTime: .atDocumentStart, forMainFrameOnly: host == nil, in: world)
            }
    }

    /// Removes `scripts` and nothing else. On macOS, uses WebKit's
    /// `_removeUserScript:` when available so other bridges stay untouched;
    /// otherwise falls back to clearing and re-adding non-extension scripts.
    private func remove(_ scripts: [WKUserScript], from controller: WKUserContentController) {
        guard !scripts.isEmpty else { return }
        #if os(macOS)
            if controller.responds(to: Self.removeUserScriptSelector) {
                for script in scripts {
                    controller.perform(Self.removeUserScriptSelector, with: script)
                }
                return
            }
        #endif
        let others = controller.userScripts.filter { script in !scripts.contains { $0 === script } }
        controller.removeAllUserScripts()
        let kept = controller.userScripts
        others.filter { script in !kept.contains { $0 === script } }.forEach(controller.addUserScript)
    }
}
