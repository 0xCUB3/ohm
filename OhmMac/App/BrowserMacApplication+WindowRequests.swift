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

    /// Shows the saved passwords in the Passwords window.
    func openPasswords() {
        OrbitPasswordsWindowController.shared.show(application: self)
    }

    func flushPendingPersistenceBeforeQuit() async {
        intelligence?.ask.saveNow()
        OhmLocalArchiveQueue.flushAllPendingWrites()
        await sync.cloud.flushPendingUploads()
        let pools = [pages] + windowCoordinator.openWindowPages
        for pool in pools { pool.archiveResidentTabStates() }
        await BrowserPersistenceFlush().run { [browser] in
            // Cookies go first, so a slow save cannot use up the time they need.
            await browser.core.engines.flushPersistentData()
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
