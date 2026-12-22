#if OHM_CHROMIUM_HOST
    import AppKit
    import Observation

    /// How many times one profile's extensions changed, observed apart from
    /// every other profile's so a badge change redraws only that profile's row.
    @Observable @MainActor
    private final class ProfileExtensionRevision {
        var value = 0
    }

    /// The person's extensions as Chromium runs them: their badges, popups,
    /// side panels and shortcuts on its own pages. It answers only what a
    /// running Chromium knows, and never starts one.
    @MainActor
    final class ChromiumExtensionPlace: BrowserExtensionPlace {
        // MARK: - Static Variables

        /// The shortest time between two refreshes of one profile's icons. A
        /// blocker's count changes many times while a page loads, and each
        /// refresh redraws the row on the main thread that also carries the
        /// page's scroll input.
        private static let refreshInterval = Duration.milliseconds(250)
        private static let scheme = "chrome-extension"

        // MARK: - Variables

        let engine = EngineKind.chromium
        private var revisions: [UUID: ProfileExtensionRevision] = [:]
        /// Profiles whose extensions changed while a refresh was too recent,
        /// refreshed together when the interval ends.
        private var pending: Set<UUID> = []
        private var refreshWindow: Task<Void, Never>?
        /// The buttons of the page a row last drew, by extension.
        private var drawn: (pageID: UUID, revision: Int, actions: [String: ExtensionAction])?

        private var host: (any OhmMacShell)? { ChromiumComposition.engineHost }
        private var pages: NativeEnginePages? { host == nil ? nil : ChromiumComposition.chromiumEngine?.pages }

        // MARK: - Actions - Refreshing

        /// Chromium changed something `profileID`'s row shows. The row
        /// refreshes at once when it last did longer ago than
        /// `refreshInterval`, and otherwise with every other change that
        /// arrives before the interval ends.
        func refresh(profile profileID: UUID) {
            pending.insert(profileID)
            guard refreshWindow == nil else { return }
            refreshPending()
        }

        /// A profile went, and its extensions' buttons with it.
        func refresh() {
            for profileID in revisions.keys { refresh(profile: profileID) }
        }

        private func refreshPending() {
            guard !pending.isEmpty else {
                refreshWindow = nil
                return
            }
            for profileID in pending { revision(of: profileID).value &+= 1 }
            pending.removeAll()
            refreshWindow = Task { [weak self] in
                try? await Task.sleep(for: Self.refreshInterval)
                self?.refreshPending()
            }
        }

        private func revision(of profileID: UUID) -> ProfileExtensionRevision {
            if let revision = revisions[profileID] { return revision }
            let revision = ProfileExtensionRevision()
            revisions[profileID] = revision
            return revision
        }

        // MARK: - Actions - Toolbar

        func action(of extensionID: String, for page: BrowserPage?, in pool: BrowserPagePool, space: SpaceModel)
            -> BrowserExtensionAction?
        {
            let revision = revision(of: space.profileID).value
            guard let pages, let page = page?.chromiumPage else { return nil }
            if drawn?.pageID != page.pageID || drawn?.revision != revision {
                let actions = pages.request(PageExtensions(pageID: page.pageID)).actions
                drawn = (page.pageID, revision, Dictionary(actions.map { ($0.id, $0) }) { first, _ in first })
            }
            return drawn?.actions[extensionID].map {
                BrowserExtensionAction(
                    icon: $0.icon.flatMap(Self.image), badge: $0.badge, label: $0.name, isEnabled: $0.enabled,
                    hasPopup: $0.hasPopup)
            }
        }

        func icon(of extensionID: String, in space: SpaceModel) async -> NSImage? {
            pages?.request(ExtensionIcons(profileID: space.profileID)).icons.first { $0.extensionID == extensionID }?
                .image.flatMap(Self.image)
        }

        /// Chromium's icons are drawn at twice the size they show at.
        private static func image(_ data: Data) -> NSImage? {
            guard let image = NSImage(data: data), let pixels = image.representations.first else { return nil }
            image.size = NSSize(width: pixels.pixelsWide / 2, height: pixels.pixelsHigh / 2)
            return image
        }

        func perform(_ extensionID: String, for page: BrowserPage?, in pool: BrowserPagePool, space: SpaceModel) {
            if let page = page?.chromiumPage { return page.runExtension(extensionID) }
            // Only an action with its own popup runs without a page.
            guard let host, let window = pool.presentationWindow,
                let source = BrowserExtensionAnchor.source(for: extensionID, in: window),
                host.runExtension(
                    extensionID, profile: space.profileID, window: pool.windowID, anchorView: source.view,
                    anchorRect: source.rect)
            else {
                return ChromiumComposition.showNativeNotice(
                    String(localized: "Open a page to use this extension."), icon: "puzzlepiece.extension")
            }
        }

        func sidePanel(of extensionID: String, for page: BrowserPage?, in pool: BrowserPagePool)
            -> (@MainActor () -> Void)?
        {
            guard let page = page?.chromiumPage, let host = BrowserExtensionSidePanelHosts.host(for: pool.windowID),
                page.sidePanelScope(extensionID) != .unavailable
            else { return nil }
            return { ChromiumSidePanelRoute(extensionID: extensionID, page: page, host: host).open() }
        }

        // MARK: - Actions - Popups

        func shownPopup(in pool: BrowserPagePool) -> String? { host?.extensionPopup(inWindow: pool.windowID) }
        func closePopup(in pool: BrowserPagePool) { host?.closeExtensionPopup(inWindow: pool.windowID) }

        // MARK: - Actions - Extensions

        /// Opens the extension's own settings page in a tab. The list names it
        /// as the engine that described the extension does, and the file is the
        /// same in both.
        func openOptions(_ extensionID: String, in space: SpaceModel) {
            guard let listed = ChromiumComposition.core?.state.installedExtensions[space.profileID],
                let options = listed.first(where: { $0.id == extensionID })?.optionsURL,
                var components = URLComponents(string: options), let window = ChromiumComposition.activeNativeWindow
            else { return }
            components.scheme = Self.scheme
            components.host = extensionID
            guard let url = components.url else { return }
            _ = ChromiumComposition.openExtensionURL(url, in: space.identity, window: window)
        }

        /// Offers the chord to the extensions of the page's own profile, as
        /// `chrome.commands` bindings. One that runs an extension's action runs
        /// it here, so its popup points at the icon a click would have used.
        func performShortcut(for event: NSEvent, page: BrowserPage) -> Bool {
            guard let host, let page = page.chromiumPage,
                let result = host.dispatchExtensionShortcut(event, page: page.pageID)
            else { return false }
            if let extensionID = result.actionExtensionID { page.runExtension(extensionID) }
            return true
        }
    }
#endif
