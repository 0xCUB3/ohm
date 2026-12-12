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
        let space = host?.browser.shownSpace.map(BrowserSpaceRuntimeAssignment.init(space:))
        OrbitSettingsWindowController.shared.show(
            application: self,
            browser: host?.browser,
            pages: host?.pages,
            spaceAssignment: space
        )
    }

    func openExtensionSettings(for space: BrowserSpaceRuntimeAssignment, in window: UUID) {
        openSettings(.extensions, for: space, in: window)
    }

    func openSettings(
        _ destination: BrowserSettingsDestination, for space: BrowserSpaceRuntimeAssignment, in window: UUID
    ) {
        let host = hostWindow(window)
        OrbitSettingsWindowController.shared.show(
            application: self,
            browser: host?.browser,
            pages: host?.pages,
            destination: destination,
            spaceAssignment: space
        )
    }

    func openPictureInPictureSettings(from source: BrowserPage?, in sourceWindow: NSWindow?) {
        let pools = [privatePages] + windowCoordinator.openWindowPages
        let sourceWindowID = sourceWindow.flatMap { window in
            pools.first { $0.presentationWindow === window }?.windowID
        }
        let preferredWindowIDs = [source?.host?.windowID, sourceWindowID].compactMap { $0 }
        let host = (preferredWindowIDs + stackedWindowIDs).lazy.compactMap(hostWindow).first
        let space = host?.browser.shownSpace.map(BrowserSpaceRuntimeAssignment.init(space:))
        OrbitSettingsWindowController.shared.show(
            application: self,
            browser: host?.browser,
            pages: host?.pages,
            destination: .general,
            spaceAssignment: space
        )
    }

    func openGettingStarted(in window: UUID) {
        openSettings(.general, for: BrowserSpaceRuntimeAssignment(spaceID: browser.selectedSpaceID ?? UUID(), profileID: browser.shownSpace?.profileID ?? UUID()), in: window)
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
