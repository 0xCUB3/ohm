import AppKit

extension BrowserMacApplication {
    private struct HostWindow {
        let browser: BrowserStore
        let pages: BrowserPagePool
        let chrome: BrowserChromeState
        let windowState: BrowserWindowStateStore?
    }

    func selectSpace(_ spaceID: UUID, in window: UUID) {
        hostWindow(window)?.browser.selectSpace(spaceID)
    }

    @discardableResult
    func openTab(_ url: URL, in space: BrowserSpaceRuntimeAssignment, window: UUID) -> Bool {
        guard let host = hostWindow(window), let target = host.browser.spaceModel(matching: space),
            !spaceAccess.isLocked(target)
        else { return false }
        host.browser.selectSpace(target.id)
        guard host.browser.openNewTab(url: url, matching: space) != nil else { return false }
        host.pages.select()
        return true
    }

    @discardableResult
    func openExternalLink(_ url: URL, in space: BrowserSpaceRuntimeAssignment, window: UUID) -> Bool {
        guard let host = hostWindow(window), host.browser.openNewTab(url: url, matching: space) != nil
        else { return false }
        host.pages.select()
        host.pages.load(url)
        host.chrome.dismissCommandPalette()
        return true
    }

    func openSettings(in window: UUID) {
        let host = hostWindow(window)
        OrbitSettingsWindowController.shared.show(
            application: self,
            browser: host?.browser
        )
    }
    func openSettings(
        _ destination: BrowserSettingsDestination, for space: BrowserSpaceRuntimeAssignment, in window: UUID
    ) {
        let host = hostWindow(window)
        OrbitSettingsWindowController.shared.show(
            application: self,
            browser: host?.browser,
            destination: destination
        )
    }

    /// Shows the passwords of `spaceID`, or of the Space the person is using, in the Passwords window.
    func openPasswords(of spaceID: UUID? = nil) {
        OrbitPasswordsWindowController.shared.show(application: self, spaceID: spaceID)
    }

    func openPictureInPictureSettings(from source: BrowserPage?, in sourceWindow: NSWindow?) {
        let pools = [privatePages] + windowCoordinator.openWindowPages
        let sourceWindowID = sourceWindow.flatMap { window in
            pools.first { $0.presentationWindow === window }?.windowID
        }
        let preferredWindowIDs = [source?.host?.windowID, sourceWindowID].compactMap { $0 }
        let host = (preferredWindowIDs + stackedWindowIDs).lazy.compactMap(hostWindow).first
        OrbitSettingsWindowController.shared.show(
            application: self,
            browser: host?.browser,
            destination: .general
        )
    }

    func openGettingStarted(in window: UUID) {
        openSettings(
            .general,
            for: BrowserSpaceRuntimeAssignment(
                spaceID: browser.selectedSpaceID ?? UUID(), profileID: browser.shownSpace?.profileID ?? UUID()),
            in: window)
    }

    func flushPendingPersistenceBeforeQuit() async {
        let pools = [pages] + windowCoordinator.openWindowPages
        for pool in pools { pool.archiveResidentTabStates() }
        await BrowserPersistenceFlush().run { [browser] in
            await browser.flushPendingSyncPersistenceUntilSettled()
            for pool in pools { await pool.flushPendingTabStateWrites() }
        }
    }

    private func hostWindow(_ id: UUID) -> HostWindow? {
        if id == privatePages.windowID {
            return HostWindow(
                browser: privateBrowser, pages: privatePages, chrome: privateChrome, windowState: nil)
        }
        guard let model = windowCoordinator.existingModel(for: id) else { return nil }
        return HostWindow(
            browser: model.browser, pages: model.pages, chrome: model.chrome, windowState: model.windowState)
    }
}
