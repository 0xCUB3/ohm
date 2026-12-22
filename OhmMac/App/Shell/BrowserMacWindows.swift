import AppKit
import SwiftUI

struct BrowserMacWindowContext {
    let browser: BrowserStore
    let pages: BrowserPagePool
    let chrome: BrowserChromeState
    let windowID: UUID
}

extension EnvironmentValues {
    @Entry var browserMacWindows: BrowserMacWindows? = nil
}

@MainActor
final class BrowserMacWindows {
    // MARK: - Types

    @MainActor
    private final class QuickWindowEntry {
        let id: UUID
        let pageID: UUID
        let lease: BrowserTransientPageLease
        let sourcePool: BrowserPagePool
        weak var controller: BrowserMacWindowController?
        var isClosing = false

        init(id: UUID, pageID: UUID, lease: BrowserTransientPageLease, sourcePool: BrowserPagePool) {
            self.id = id
            self.pageID = pageID
            self.lease = lease
            self.sourcePool = sourcePool
        }

        func closePage() {
            lease.release()
        }
    }

    // MARK: - Variables

    private static let reopenedPagesSettle: Duration = .seconds(60)

    private unowned let application: BrowserMacApplication
    unowned let engineHost: any BrowserMacEngineHost

    private var controllers: [BrowserMacWindowController] = []
    private var quickWindows: [UUID: QuickWindowEntry] = [:]

    var activeBrowserWindow: NSWindow? {
        let browsing = controllers.filter(\.kind.hasWindowModel).map(\.window)
        if let key = NSApp.keyWindow, browsing.contains(where: { $0 === key }) { return key }
        return browsing.first { $0.isMainWindow } ?? browsing.first
    }

    var activeContext: BrowserMacWindowContext? {
        context(showing: NSApp.keyWindow)
    }

    var activeActions: BrowserCommandActions? {
        actions(showing: NSApp.keyWindow)
    }

    var activeQuickWindowActions: BrowserCommandActions? {
        guard let entry = quickWindow(showing: NSApp.keyWindow), let page = entry.lease.page else { return nil }
        return BrowserCommandActions(
            browser: entry.sourcePool.browser, pages: entry.sourcePool, chrome: chrome(for: entry.sourcePool),
            windows: self, spaceAccess: application.spaceAccess, targetWindowID: entry.sourcePool.windowID,
            quickWindowPage: page)
    }

    var keyChildParentPageActions: BrowserCommandActions? {
        guard let parent = NSApp.keyWindow?.parent else { return nil }
        return actions(showing: parent)
    }

    var isQuickWindowKey: Bool {
        quickWindow(showing: NSApp.keyWindow) != nil
    }

    var isShellWindowKey: Bool {
        controller(showing: NSApp.keyWindow) != nil
    }

    var windowToBringForward: BrowserMacWindowController? {
        if let window = activeBrowserWindow, let controller = controller(showing: window) { return controller }
        return controllers.first { $0.kind == .private }
    }

    init(application: BrowserMacApplication, engineHost: any BrowserMacEngineHost) {
        self.application = application
        self.engineHost = engineHost
    }

    // MARK: - Lookup

    func window(for id: UUID?) -> NSWindow? {
        guard let id else { return controllers.first(where: \.kind.hasWindowModel)?.window }
        return controllers.first { $0.windowID == id && $0.kind.identifier == nil }?.window
    }

    func browserWindowID(of window: NSWindow) -> UUID? {
        controller(showing: window).flatMap { $0.kind.hasWindowModel ? $0.windowID : nil }
    }

    func pageRowWindowID(of window: NSWindow) -> UUID? {
        controller(showing: window).flatMap { $0.kind.hasPageRow ? $0.windowID : nil }
    }

    func isBrowserWindowOpen(_ id: UUID) -> Bool {
        controllers.contains { $0.kind.hasWindowModel && $0.windowID == id }
    }

    func isPrivateWindow(_ id: UUID) -> Bool {
        controllers.contains { $0.kind == .private && $0.windowID == id }
    }

    func contextBringingBrowserWindowForward() -> BrowserMacWindowContext? {
        if let context = activeContext { return context }
        let coordinator = application.windowCoordinator
        if let window = activeBrowserWindow, let controller = controller(showing: window),
            let model = coordinator.existingModel(for: controller.windowID)
        {
            controller.bringForward()
            return Self.context(of: model)
        }
        let request = BrowserMacWindowRequest.normal(sourceWindowID: nil)
        open(request, activation: .key)
        return coordinator.existingModel(for: request.id).map(Self.context(of:))
    }

    private static func context(of model: BrowserMacWindowModel) -> BrowserMacWindowContext {
        BrowserMacWindowContext(
            browser: model.browser, pages: model.pages, chrome: model.chrome, windowID: model.id)
    }

    private func controller(showing window: NSWindow?) -> BrowserMacWindowController? {
        guard let window else { return nil }
        return controllers.first { $0.window === window }
    }

    private func windowModel(showing window: NSWindow?) -> BrowserMacWindowModel? {
        guard let controller = controller(showing: window), controller.kind.hasWindowModel else { return nil }
        return application.windowCoordinator.existingModel(for: controller.windowID)
    }

    private func context(showing window: NSWindow?) -> BrowserMacWindowContext? {
        if controller(showing: window)?.kind == .private {
            return BrowserMacWindowContext(
                browser: application.privateBrowser, pages: application.privatePages,
                chrome: application.privateChrome, windowID: application.privatePages.windowID)
        }
        return windowModel(showing: window).map(Self.context(of:))
    }

    private func actions(showing window: NSWindow?) -> BrowserCommandActions? {
        guard let context = context(showing: window) else { return nil }
        return BrowserCommandActions(
            browser: context.browser, pages: context.pages, chrome: context.chrome, windows: self,
            spaceAccess: application.spaceAccess, targetWindowID: context.windowID)
    }

    private func controller(_ kind: BrowserMacWindowKind, id: UUID? = nil) -> BrowserMacWindowController? {
        controllers.first { $0.kind == kind && (id == nil || $0.windowID == id) }
    }

    private func quickWindow(showing window: NSWindow?) -> QuickWindowEntry? {
        guard let window, let controller = controller(showing: window) else { return nil }
        return quickWindows[controller.windowID]
    }

    private func chrome(for pool: BrowserPagePool) -> BrowserChromeState {
        if pool === application.privatePages { return application.privateChrome }
        return application.windowCoordinator.existingModel(for: pool.windowID)?.chrome ?? application.chrome
    }

    func isOpen(_ kind: BrowserMacWindowKind) -> Bool {
        controller(kind) != nil
    }

    private func bringForwardOpenWindow(of kind: BrowserMacWindowKind) -> Bool {
        guard kind.isSingleton, let existing = controller(kind) else { return false }
        existing.present(.key)
        return true
    }

    // MARK: - Launch

    func openLaunchWindows(activation: BrowserMacWindowActivation = .key) {
        guard
            let plan = try? application.browser.core.query(LaunchWindows(environment: application.launchEnvironment)),
            !plan.windowIDs.isEmpty
        else {
            open(.initial, activation: activation)
            return
        }
        open(plan, activation: activation)
    }

    private func open(
        _ plan: LaunchWindowPlan, activation: BrowserMacWindowActivation = .key,
        placing place: ((BrowserMacWindow) -> Void)? = nil, onStartupChoice: Bool = true
    ) {
        application.startupWindowID = onStartupChoice ? plan.startupWindowID : nil
        if plan.quitWhileReopening, !Self.reopensPagesAfterQuit() {
            application.startPageWindowIDs = Set(plan.windowIDs)
        }
        beginReopeningPages()
        for id in plan.windowIDs {
            let isStartup = id == plan.startupWindowID
            open(.reopening(id), activation: isStartup ? activation : .background, placing: isStartup ? place : nil)
        }
        application.startPageWindowIDs = []
    }

    /// Whether to open the pages again. Nobody may be at a Mac that serves the person's other devices, so
    /// the question answers itself after a while with the choice that can't fail again. The tabs stay.
    private static func reopensPagesAfterQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Ohm quit unexpectedly while reopening your pages.")
        alert.informativeText = String(localized: "Do you want to try to reopen them?")
        alert.addButton(withTitle: String(localized: "Reopen"))
        alert.addButton(withTitle: String(localized: "Don’t Reopen"))
        NSApp.activate(ignoringOtherApps: true)
        let patience = Timer(timeInterval: 30, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.abortModal() }
        }
        RunLoop.main.add(patience, forMode: .modalPanel)
        defer { patience.invalidate() }
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func beginReopeningPages() {
        let core = application.browser.core
        _ = try? core.send(BeginReopeningPages())
        Task { @MainActor in
            try? await Task.sleep(for: Self.reopenedPagesSettle)
            _ = try? core.send(FinishReopeningPages())
        }
    }

    // MARK: - Browser & Private Windows

    func open(
        _ request: BrowserMacWindowRequest, activation: BrowserMacWindowActivation,
        placing place: ((BrowserMacWindow) -> Void)? = nil
    ) {
        let kind = BrowserMacWindowKind.browsing(request)
        if let existing = controllers.first(where: { $0.kind.hasWindowModel && $0.windowID == request.id }) {
            existing.present(activation)
            return
        }
        guard let model = application.windowCoordinator.model(for: request) else { return }
        show(
            kind, id: request.id, closeGate: model.closeGate,
            cascadingFrom: NSApp.keyWindow.flatMap { browserWindowID(of: $0) == nil ? nil : $0 }, placing: place,
            activation: activation, content: { _ in application.browserWindowContent(model) },
            closed: { [weak self] controller in
                self?.forget(controller)
                self?.application.windowCoordinator.closeWindow(controller.windowID)
            })
    }

    /// Opens a window beside `source` on the Start Page, as Safari does. A page is in one window at a time, so
    /// showing the same tab would take it out of the window the person was using.
    func openNewWindow(beside source: UUID?) {
        let request = BrowserMacWindowRequest.normal(sourceWindowID: source)
        application.startPageWindowIDs = [request.id]
        open(request, activation: .key)
        application.startPageWindowIDs = []
    }

    /// Moves a tab and its live page from the window `source` to a window of its own.
    func openNewWindow(moving item: BrowserTabDragItem, from source: UUID) {
        let request = BrowserMacWindowRequest.normal(sourceWindowID: source)
        let coordinator = application.windowCoordinator
        guard coordinator.model(for: request) != nil else { return }
        guard coordinator.move(item, from: source, to: request.id) else {
            coordinator.closeWindow(request.id)
            return
        }
        open(request, activation: .key)
    }

    func openPrivateWindow() {
        guard !bringForwardOpenWindow(of: .private) else { return }
        let privatePages = application.privatePages
        application.pagePoolRegistry.register(
            privatePages, browser: application.privateBrowser, for: privatePages.windowID)
        show(
            .private, id: privatePages.windowID, closeGate: application.privateWindowCloseGate,
            content: { _ in application.privateWindowContent },
            closed: { [weak self] controller in self?.privateWindowClosed(controller) })
    }

    func openInPrivateWindow(_ url: URL) {
        openPrivateWindow()
        guard application.privateBrowser.openNewTab(url: url) != nil else { return }
        application.privatePages.select()
        application.privatePages.load(url)
    }

    func openSettings(
        _ destination: BrowserSettingsDestination, for space: BrowserSpaceRuntimeAssignment, in windowID: UUID
    ) {
        application.openSettings(destination, for: space, in: windowID)
    }

    /// Opens the privacy report of `space`, in place of one open for another.
    func openPrivacyReport(for space: SpaceModel, in browser: BrowserStore) {
        controllers.first { $0.kind == .privacyReport }?.window.close()
        show(
            .privacyReport,
            content: { _ in
                BrowserPrivacyReportView(browser: browser, space: space, access: application.spaceAccess)
            },
            closed: { [weak self] controller in self?.forget(controller) })
    }

    // MARK: - Quick Windows

    /// Presents a compact popup Quick Window for `request`, claiming the
    /// already-adopted page from `sourcePages` when `openedPageID` is set (so
    /// WebKit keeps owning `window.opener` and `about:blank` -> `location`
    /// navigation), or opening a fresh transient page in the requested Space
    /// otherwise.
    func openQuickWindow(_ request: BrowserQuickWindowRequest, from sourcePages: BrowserPagePool) {
        guard !sourcePages.browser.isClosed else {
            if let openedPageID = request.openedPageID {
                sourcePages.host.takePopupWindowPage(openedPageID)?.release(keepingState: false)
            }
            return
        }
        guard let space = sourcePages.browser.spaceModel(matching: request.assignment),
            !application.spaceAccess.isLocked(space)
        else {
            if let openedPageID = request.openedPageID {
                sourcePages.host.takePopupWindowPage(openedPageID)?.release(keepingState: false)
            }
            return
        }
        let lease: BrowserTransientPageLease?
        if let openedPageID = request.openedPageID {
            lease = sourcePages.takePopupWindowPageLease(pageID: openedPageID, url: request.url)
        } else {
            lease = sourcePages.makeTransientPageLease(
                url: request.url, in: space, presentation: .quickWindow)
        }
        guard let lease, let page = lease.page else { return }

        let shellWindowID = UUID()
        let entry = QuickWindowEntry(
            id: shellWindowID, pageID: page.corePage.id, lease: lease, sourcePool: sourcePages)
        quickWindows[shellWindowID] = entry

        show(
            .quickWindow,
            id: shellWindowID,
            placing: { [weak sourceWindow = sourcePages.presentationWindow] window in
                let frame = Self.popupFrame(
                    for: request.geometry,
                    relativeTo: sourceWindow,
                    frameRectForContentRect: { window.frameRect(forContentRect: $0) }
                )
                window.setFrame(frame, display: false)
                window.title = Self.quickWindowTitle(for: page, fallbackURL: request.url)
                window.subtitle = Self.quickWindowSubtitle(for: page, fallbackURL: request.url)
                if page.isPrivateBrowsing {
                    window.appearance = NSAppearance(named: .darkAqua)
                }
                window.contentView?.layoutSubtreeIfNeeded()
            },
            activation: .key,
            content: { window in
                BrowserQuickWindowView(page: page, fallbackURL: request.url, window: window)
            },
            closed: { [weak self] controller in
                self?.quickWindowClosed(controller)
            }
        )
        entry.controller = controller(.quickWindow, id: shellWindowID)
        sourcePages.browser.core.followClosedTransientPages(entry) { [weak self, weak entry] closed in
            guard let self, let entry, closed.pageID == entry.pageID else { return }
            self.closeQuickWindow(entry)
        }
    }

    func closeQuickWindowsWithoutAsking() {
        for entry in Array(quickWindows.values) {
            closeQuickWindow(entry)
        }
    }

    func closeQuickWindows(ownedBy pool: BrowserPagePool) {
        for entry in Array(quickWindows.values) where entry.sourcePool === pool {
            closeQuickWindow(entry)
        }
    }

    private func closeQuickWindow(_ entry: QuickWindowEntry) {
        guard !entry.isClosing else { return }
        entry.isClosing = true
        entry.controller?.window.closeAfterApproval()
    }

    private func quickWindowClosed(_ controller: BrowserMacWindowController) {
        forget(controller)
        guard let entry = quickWindows.removeValue(forKey: controller.windowID) else { return }
        entry.closePage()
    }

    /// Computes a clamped AppKit frame for a popup window from DOM
    /// `window.open` geometry, defaulting to `quickWindowContentSize` centered
    /// over `sourceWindow` (or the visible screen when there is none).
    static func popupFrame(
        for geometry: BrowserQuickWindowGeometry?,
        relativeTo sourceWindow: NSWindow?,
        screens: [NSScreen] = NSScreen.screens,
        frameRectForContentRect: (NSRect) -> NSRect = { $0 }
    ) -> NSRect {
        popupFrame(
            for: geometry,
            sourceFrame: sourceWindow?.frame,
            fallbackScreen: (sourceWindow?.screen ?? NSScreen.main ?? screens.first).map {
                (frame: $0.frame, visibleFrame: $0.visibleFrame)
            },
            screens: screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) },
            frameRectForContentRect: frameRectForContentRect
        )
    }

    static func popupFrame(
        for geometry: BrowserQuickWindowGeometry?,
        sourceFrame: NSRect?,
        fallbackScreen: (frame: NSRect, visibleFrame: NSRect)?,
        screens: [(frame: NSRect, visibleFrame: NSRect)],
        frameRectForContentRect: (NSRect) -> NSRect = { $0 }
    ) -> NSRect {
        let defaultSize = BrowserMacWindowKind.quickWindowContentSize
        let minContent = BrowserMacWindowKind.quickWindowMinimumContentSize
        let requestedContent = NSSize(
            width: geometry?.width.map { CGFloat($0) } ?? defaultSize.width,
            height: geometry?.height.map { CGFloat($0) } ?? defaultSize.height
        )
        let primaryTop = screens.first?.frame.maxY ?? fallbackScreen?.frame.maxY ?? 0
        let desiredFrameSize = frameRectForContentRect(NSRect(origin: .zero, size: requestedContent)).size
        let targetScreen = targetScreen(
            for: geometry, primaryTop: primaryTop, fallback: fallbackScreen, screens: screens)
        guard let visible = targetScreen?.visibleFrame else {
            let size = frameRectForContentRect(
                NSRect(
                    origin: .zero,
                    size: NSSize(
                        width: max(minContent.width, requestedContent.width),
                        height: max(minContent.height, requestedContent.height)))
            ).size
            return NSRect(origin: .zero, size: size)
        }

        let chromeHeight = max(0, desiredFrameSize.height - requestedContent.height)
        let chromeWidth = max(0, desiredFrameSize.width - requestedContent.width)
        let maxContentWidth = max(minContent.width, visible.width - chromeWidth)
        let maxContentHeight = max(minContent.height, visible.height - chromeHeight)
        let clampedContent = NSSize(
            width: min(max(requestedContent.width, minContent.width), maxContentWidth),
            height: min(max(requestedContent.height, minContent.height), maxContentHeight)
        )
        var frameSize = frameRectForContentRect(NSRect(origin: .zero, size: clampedContent)).size
        frameSize.width = min(frameSize.width, visible.width)
        frameSize.height = min(frameSize.height, visible.height)

        let rawOrigin: NSPoint
        if let x = geometry?.x, let y = geometry?.y, x.isFinite, y.isFinite {
            rawOrigin = NSPoint(x: CGFloat(x), y: primaryTop - CGFloat(y) - frameSize.height)
        } else if let sourceFrame {
            rawOrigin = NSPoint(
                x: sourceFrame.midX - frameSize.width / 2,
                y: sourceFrame.midY - frameSize.height / 2
            )
        } else {
            rawOrigin = NSPoint(
                x: visible.midX - frameSize.width / 2,
                y: visible.midY - frameSize.height / 2
            )
        }
        let clampedOrigin = NSPoint(
            x: min(max(rawOrigin.x, visible.minX), max(visible.minX, visible.maxX - frameSize.width)),
            y: min(max(rawOrigin.y, visible.minY), max(visible.minY, visible.maxY - frameSize.height))
        )
        return NSRect(origin: clampedOrigin, size: frameSize)
    }

    private static func targetScreen(
        for geometry: BrowserQuickWindowGeometry?,
        primaryTop: CGFloat,
        fallback: (frame: NSRect, visibleFrame: NSRect)?,
        screens: [(frame: NSRect, visibleFrame: NSRect)]
    ) -> (frame: NSRect, visibleFrame: NSRect)? {
        if let x = geometry?.x, let y = geometry?.y, x.isFinite, y.isFinite {
            let point = NSPoint(x: CGFloat(x), y: primaryTop - CGFloat(y))
            if let match = screens.first(where: { $0.frame.contains(point) }) {
                return match
            }
        }
        return fallback ?? screens.first
    }

    static func quickWindowTitle(for page: BrowserPage, fallbackURL: URL) -> String {
        let trimmed = page.live.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let url = page.live.displayURL ?? page.live.pendingNavigationURL ?? fallbackURL
        if let host = url.host(), !host.isEmpty { return host }
        if url.scheme?.lowercased() == "about" { return url.absoluteString }
        return ProductIdentity.name
    }

    static func quickWindowSubtitle(for page: BrowserPage, fallbackURL: URL) -> String {
        let url = page.live.displayURL ?? page.live.pendingNavigationURL ?? fallbackURL
        let origin: String
        if let host = url.host(), !host.isEmpty {
            origin = host
        } else if url.scheme?.lowercased() == "about" {
            origin = url.absoluteString
        } else {
            origin = ""
        }
        if page.isPrivateBrowsing {
            let label = String(localized: "Private Browsing")
            return origin.isEmpty ? label : "\(label) · \(origin)"
        }
        return origin
    }

    private func privateWindowClosed(_ controller: BrowserMacWindowController) {
        closeQuickWindows(ownedBy: application.privatePages)
        forget(controller)
        let profiles = application.privateBrowser.spaceModels.map(\.profileID)
        application.pagePoolRegistry.unregister(application.privatePages, for: controller.windowID)
        application.closePrivateBrowsingWindow()
        engineHost.windowClosed(controller.windowID, releasingProfiles: profiles)
    }

    // MARK: - Presenting

    private func show<Content: View>(
        _ kind: BrowserMacWindowKind, id: UUID = UUID(), closeGate: BrowserWindowCloseGate? = nil,
        cascadingFrom source: NSWindow? = nil, placing place: ((BrowserMacWindow) -> Void)? = nil,
        activation: BrowserMacWindowActivation = .key,
        content: (BrowserMacWindow) -> Content, closed: @escaping @MainActor (BrowserMacWindowController) -> Void
    ) {
        let controller = BrowserMacWindowController(
            kind: kind, windowID: id, closeGate: closeGate,
            content: { window in content(window).environment(\.browserMacWindows, self) }, closed: closed)
        controllers.append(controller)
        controller.place(cascadingFrom: source)
        place?(controller.window)
        controller.present(activation)
    }

    private func forget(_ controller: BrowserMacWindowController) {
        controllers.removeAll { $0 === controller }
    }
}
