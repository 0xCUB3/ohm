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

    /// Where a Mini Window's page becomes a tab.
    private struct PromotionTarget {
        let context: BrowserMacWindowContext
        /// The window to show once the page is in it, when none was open.
        let opens: BrowserMacWindowRequest?
    }

    /// Gives a window the scheme the application draws in. SwiftUI keeps the last scheme it was given when the choice
    /// goes back to the system's and gives it none.
    private struct ShownColorScheme: ViewModifier {
        var isPrivate = false

        func body(content: Content) -> some View {
            content.preferredColorScheme(isPrivate ? .dark : BrowserDeviceAppearanceStore.shared.shownColorScheme)
        }
    }

    // MARK: - Variables

    private static let reopenedPagesSettle: Duration = .seconds(60)

    private unowned let application: BrowserMacApplication
    unowned let engineHost: any BrowserMacEngineHost
    private var controllers: [BrowserMacWindowController] = []
    private var quickWindows: [UUID: BrowserQuickWindowModel] = [:]

    var activeBrowserWindow: NSWindow? {
        let browsing = controllers.filter(\.kind.hasWindowModel).map(\.window)
        if let key = NSApp.keyWindow, browsing.contains(where: { $0 === key }) { return key }
        return browsing.first { $0.isMainWindow } ?? browsing.first
    }

    var activeContext: BrowserMacWindowContext? { context(showing: NSApp.keyWindow) }
    var activeActions: BrowserCommandActions? { actions(showing: NSApp.keyWindow) }
    /// The browser window in front, even while another of the app's windows has the keyboard.
    var frontContext: BrowserMacWindowContext? {
        activeContext ?? context(showing: activeBrowserWindow ?? NSApp.mainWindow)
    }

    var activeQuickWindowActions: BrowserCommandActions? {
        guard let model = quickWindow(showing: NSApp.keyWindow), let page = model.page else { return nil }
        return BrowserCommandActions(
            browser: model.pool.browser, pages: model.pool, chrome: model.chrome,
            windows: self, spaceAccess: application.spaceAccess, targetWindowID: model.pool.windowID,
            quickWindowPage: page)
    }

    var keyChildParentPageActions: BrowserCommandActions? { NSApp.keyWindow?.parent.flatMap(actions(showing:)) }
    /// The browser windows, which a tab moves between.
    var coordinator: BrowserMacWindowCoordinator { application.windowCoordinator }
    var isQuickWindowKey: Bool { quickWindow(showing: NSApp.keyWindow) != nil }

    var windowToBringForward: BrowserMacWindowController? {
        activeBrowserWindow.flatMap(controller(showing:)) ?? controllers.first { $0.kind == .private }
    }

    init(application: BrowserMacApplication, engineHost: any BrowserMacEngineHost) {
        self.application = application
        self.engineHost = engineHost
        BrowserDialogPresenter.colorBehind = { [weak self] in
            self?.context(showing: $0)?.pages.activePage?.sampledTopColor
        }
        // A Mini Window with no browser window open has the app's own pages, whose popups open like any other's.
        application.pages.popupWindowPresenter = { [weak self, weak pages = application.pages] request in
            guard let pages else { return }
            self?.openQuickWindow(request, from: pages)
        }
    }

    // MARK: - Lookup

    func window(for id: UUID?) -> NSWindow? {
        guard let id else { return controllers.first(where: \.kind.hasWindowModel)?.window }
        return controllers.first { $0.windowID == id }?.window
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
    func isPrivateWindow(_ id: UUID) -> Bool { controllers.contains { $0.kind == .private && $0.windowID == id } }

    func bringForward(_ id: UUID) {
        controllers.first { $0.kind.hasWindowModel && $0.windowID == id }?.bringForward()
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
        BrowserMacWindowContext(browser: model.browser, pages: model.pages, chrome: model.chrome, windowID: model.id)
    }

    private func controller(showing window: NSWindow?) -> BrowserMacWindowController? {
        guard let window else { return nil }
        return controllers.first { $0.window === window }
    }

    private func context(showing window: NSWindow?) -> BrowserMacWindowContext? {
        guard let controller = controller(showing: window) else { return nil }
        if controller.kind == .private {
            return BrowserMacWindowContext(
                browser: application.privateBrowser, pages: application.privatePages,
                chrome: application.privateChrome, windowID: application.privatePages.windowID)
        }
        guard controller.kind.hasWindowModel else { return nil }
        return application.windowCoordinator.existingModel(for: controller.windowID).map(Self.context(of:))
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

    private func quickWindow(showing window: NSWindow?) -> BrowserQuickWindowModel? {
        controller(showing: window).flatMap { quickWindows[$0.windowID] }
    }

    func isOpen(_ kind: BrowserMacWindowKind) -> Bool { controller(kind) != nil }

    private func bringForwardOpenWindow(of kind: BrowserMacWindowKind) -> Bool {
        guard kind.isSingleton, let existing = controller(kind) else { return false }
        existing.present(.key)
        return true
    }

    // MARK: - Launch

    func openLaunchWindows(activation: BrowserMacWindowActivation = .key) {
        defer { application.startupWindowID = nil }
        guard
            let plan = try? application.browser.core.query(LaunchWindows(environment: application.launchEnvironment)),
            !plan.windowIDs.isEmpty
        else { return open(.initial, activation: activation) }
        application.startupWindowID = plan.startupWindowID
        if plan.quitWhileReopening, !Self.reopensPagesAfterQuit() {
            application.startPageWindowIDs = Set(plan.windowIDs)
        }
        beginReopeningPages()
        for id in plan.windowIDs {
            open(.reopening(id), activation: id == plan.startupWindowID ? activation : .background)
        }
        application.startPageWindowIDs = []
    }

    /// Aborts after 30 s so an unattended Mac never stalls behind the modal.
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

    func open(_ request: BrowserMacWindowRequest, activation: BrowserMacWindowActivation) {
        if let existing = controllers.first(where: { $0.kind.hasWindowModel && $0.windowID == request.id }) {
            return existing.present(activation)
        }
        guard let model = application.windowCoordinator.model(for: request) else { return }
        show(
            .browsing(request), id: request.id, closeGate: model.closeGate,
            cascadingFrom: NSApp.keyWindow.flatMap { browserWindowID(of: $0) == nil ? nil : $0 },
            activation: activation,
            content: { _ in application.browserWindowContent(model).modifier(ShownColorScheme()) },
            closed: { [weak self] controller in
                self?.forget(controller)
                self?.application.windowCoordinator.closeWindow(controller.windowID)
            })
    }

    func openNewWindow(beside source: UUID?) {
        if source == nil, !controllers.contains(where: { $0.kind.hasWindowModel }),
            let reopened = try? application.browser.core.query(
                WindowToReopen(windowIDs: application.stackedWindowIDs))
        {
            open(.reopening(reopened.windowID), activation: .key)
            return
        }
        let request = BrowserMacWindowRequest.normal(sourceWindowID: source)
        application.startPageWindowIDs = [request.id]
        open(request, activation: .key)
        application.startPageWindowIDs = []
    }

    /// - Parameter point: Where on the screen the tab was let go, which the window's top then lies under.
    func openNewWindow(moving item: BrowserTabDragItem, from source: UUID, at point: NSPoint? = nil) {
        let request = BrowserMacWindowRequest.normal(sourceWindowID: source)
        let coordinator = application.windowCoordinator
        guard coordinator.model(for: request) != nil else { return }
        guard coordinator.move(item, from: source, to: request.id) else { return coordinator.closeWindow(request.id) }
        open(request, activation: .key)
        if let point { controllers.first { $0.windowID == request.id }?.place(under: point) }
    }

    func openPrivateWindow() {
        guard !bringForwardOpenWindow(of: .private) else { return }
        let privatePages = application.privatePages
        application.pagePoolRegistry.register(
            privatePages, browser: application.privateBrowser, for: privatePages.windowID)
        show(
            .private, id: privatePages.windowID, closeGate: application.privateWindowCloseGate,
            content: { _ in application.privateWindowContent },
            closed: { [weak self] in self?.privateWindowClosed($0) })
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

    func openHealthCheck() {
        OrbitSettingsWindowController.shared.showHealth(application: application)
    }

    func openPrivacyReport(for space: SpaceModel, in browser: BrowserStore) {
        controllers.first { $0.kind == .privacyReport }?.window.close()
        show(
            .privacyReport,
            content: { _ in BrowserPrivacyReportView(browser: browser, space: space, access: application.spaceAccess) },
            closed: { [weak self] in self?.forget($0) })
    }

    // MARK: - Mini Windows

    /// Opens a Mini Window that asks for an address, in the Space of the window it is asked from. With no window open
    /// it takes the Space a window would open on, or that window itself while the Space is locked.
    func openNewQuickWindow(beside windowID: UUID? = nil) {
        if let current = quickWindow(showing: NSApp.keyWindow) {
            openQuickWindow(.empty(spaceAssignment: current.assignment), from: openPool(for: current))
        } else if let context = context(showing: windowID.map(window(for:)) ?? activeBrowserWindow) {
            guard let space = context.browser.shownSpace else { return }
            openQuickWindow(
                .empty(spaceAssignment: .init(space: space), targetWindowID: context.windowID), from: context.pages)
        } else if let spaceID = (try? application.browser.core.query(StandaloneQuickWindowSpace()))?.spaceID,
            let space = application.browser.spaceModel(spaceID)
        {
            openQuickWindow(.empty(spaceAssignment: .init(space: space)), from: application.pages)
        } else {
            openNewWindow(beside: nil)
        }
    }

    /// Claims `openedPageID` when set so WebKit preserves `window.opener` and initial navigation. Answers whether the
    /// window opened.
    @discardableResult
    func openQuickWindow(_ request: BrowserQuickWindowRequest, from sourcePages: BrowserPagePool) -> Bool {
        guard !sourcePages.browser.isClosed,
            let space = sourcePages.browser.spaceModel(matching: request.assignment),
            !application.spaceAccess.isLocked(space)
        else {
            if let openedPageID = request.openedPageID {
                sourcePages.host.takePopupWindowPage(openedPageID)?.release(keepingState: false)
            }
            return false
        }
        var lease: BrowserTransientPageLease?
        if let url = request.initialURL {
            lease =
                request.openedPageID.flatMap { sourcePages.takePopupWindowPageLease(pageID: $0, url: url) }
                ?? sourcePages.makeTransientPageLease(url: url, in: space, presentation: .quickWindow)
            guard lease?.page != nil else { return false }
        }

        let shellWindowID = UUID()
        let model = BrowserQuickWindowModel(
            assignment: request.assignment, pool: sourcePages, address: request.initialURL, lease: lease)
        let isPrivate = sourcePages.browser.isPrivateBrowsing
        quickWindows[shellWindowID] = model
        show(
            .quickWindow, id: shellWindowID,
            placing: { [weak sourceWindow = sourcePages.presentationWindow] window in
                if request.geometry?.allowsResizing == false { window.styleMask.remove(.resizable) }
                // The size a page asks for is its own, so the bar and the bezel lie outside it.
                let asksForSize = request.geometry?.width != nil || request.geometry?.height != nil
                window.setFrame(
                    Self.popupFrame(
                        for: request.geometry, relativeTo: sourceWindow,
                        frameRectForContentRect: { content in
                            guard asksForSize else { return window.frameRect(forContentRect: content) }
                            let size = OrbitMiniBar.outerSize(showing: content.size)
                            return window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
                        }),
                    display: false)
                window.title = model.title
                if isPrivate { window.appearance = NSAppearance(named: .darkAqua) }
            },
            activation: .key,
            content: { [weak self, spaceAccess = application.spaceAccess] window in
                BrowserQuickWindowView(
                    model: model, spaceAccess: spaceAccess, window: window,
                    navigate: { [weak self, weak model] in
                        guard let self, let model else { return false }
                        return model.open($0, on: openPool(for: model))
                    },
                    open: { [weak self, weak model] in model.map { self?.promoteQuickWindow($0) } },
                    ask: { [weak self, weak model] in model.map { self?.promoteQuickWindow($0, asking: true) } }
                )
                .modifier(ShownColorScheme(isPrivate: isPrivate))
            },
            closed: { [weak self] in self?.quickWindowClosed($0) })
        model.controller = controller(.quickWindow, id: shellWindowID)
        sourcePages.browser.core.followClosedTransientPages(model) { [weak model] closed in
            guard let model, closed.pageID == model.lease?.pageID else { return }
            model.close()
        }
        return true
    }

    func closeQuickWindowsWithoutAsking() {
        for model in Array(quickWindows.values) { model.close() }
    }

    func closeQuickWindows(ownedBy pool: BrowserPagePool) {
        for model in Array(quickWindows.values) where model.pool === pool { model.close() }
    }

    /// The pages of the window `model` opened over, or the app's own once that window closed.
    private func openPool(for model: BrowserQuickWindowModel) -> BrowserPagePool {
        model.pool.isWindowOpen || model.pool.browser.isPrivateBrowsing ? model.pool : application.pages
    }

    /// The window `model`'s page becomes a tab of: the one it opened over, or once that closed the frontmost over the
    /// same Spaces, or with none open the one a Dock click would open.
    private func promotionTarget(for model: BrowserQuickWindowModel) -> PromotionTarget? {
        if model.pool.isWindowOpen, let context = context(showing: model.pool.presentationWindow) {
            return PromotionTarget(context: context, opens: nil)
        }
        guard !model.pool.browser.isPrivateBrowsing else { return nil }
        if let front = application.normalWindowModels().first(where: { isBrowserWindowOpen($0.id) }) {
            return PromotionTarget(context: Self.context(of: front), opens: nil)
        }
        guard
            let reopened = try? application.browser.core.query(
                WindowToReopen(windowIDs: application.stackedWindowIDs))
        else { return nil }
        let request = BrowserMacWindowRequest.reopening(reopened.windowID)
        return application.windowCoordinator.model(for: request)
            .map { PromotionTarget(context: Self.context(of: $0), opens: request) }
    }

    /// Moves the live page into a tab, so what was typed and what plays there go on, and closes the Mini Window.
    /// `asking` then asks about the page, which Ask reads from the tab on show.
    private func promoteQuickWindow(_ model: BrowserQuickWindowModel, asking: Bool = false) {
        guard model.phase == .browsing, model.page != nil,
            model.space.map(application.spaceAccess.isLocked) == false, let target = promotionTarget(for: model)
        else { return }
        let destination = target.context
        let isKept = model.promote { page, lease in
            BrowserTransientPagePromotion(
                page: page.corePage, url: page.live.documentURL ?? model.address,
                destinationAssignment: model.assignment
            ).perform(
                in: destination.browser, isLocked: application.spaceAccess.isLocked,
                adoptPage: { destination.pages.adoptTransientPage(lease, as: $0, in: $1) }) != nil
        }
        guard isKept else {
            if let unshown = target.opens { application.windowCoordinator.closeWindow(unshown.id) }
            return
        }
        destination.pages.select()
        if let request = target.opens {
            open(request, activation: .key)
        } else {
            controllers.first { $0.windowID == destination.windowID }?.bringForward()
        }
        model.close()
        if asking { destination.chrome.openAsk(attachingPage: true) }
    }

    private func quickWindowClosed(_ controller: BrowserMacWindowController) {
        forget(controller)
        quickWindows.removeValue(forKey: controller.windowID)?.release()
    }

    static func popupFrame(
        for geometry: BrowserQuickWindowGeometry?, relativeTo sourceWindow: NSWindow?,
        screens: [NSScreen] = NSScreen.screens, frameRectForContentRect: (NSRect) -> NSRect = { $0 }
    ) -> NSRect {
        let fallback = (sourceWindow?.screen ?? NSScreen.main ?? screens.first).map {
            (frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        return popupFrame(
            for: geometry, sourceFrame: sourceWindow?.frame, fallbackScreen: fallback,
            screens: screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) },
            frameRectForContentRect: frameRectForContentRect)
    }

    static func popupFrame(
        for geometry: BrowserQuickWindowGeometry?, sourceFrame: NSRect?,
        fallbackScreen: (frame: NSRect, visibleFrame: NSRect)?,
        screens: [(frame: NSRect, visibleFrame: NSRect)], frameRectForContentRect: (NSRect) -> NSRect = { $0 }
    ) -> NSRect {
        let defaultSize = BrowserMacWindowKind.quickWindowContentSize
        let minContent = BrowserMacWindowKind.quickWindowMinimumContentSize
        let requested = NSSize(
            width: geometry?.width.flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil } ?? defaultSize.width,
            height: geometry?.height.flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil } ?? defaultSize.height)
        let primaryTop = screens.first?.frame.maxY ?? fallbackScreen?.frame.maxY ?? 0
        let screen = targetScreen(for: geometry, primaryTop: primaryTop, fallback: fallbackScreen, screens: screens)
        guard let visible = screen?.visibleFrame else {
            let clamped = NSSize(
                width: max(minContent.width, requested.width), height: max(minContent.height, requested.height))
            return NSRect(origin: .zero, size: frameRectForContentRect(NSRect(origin: .zero, size: clamped)).size)
        }

        let desired = frameRectForContentRect(NSRect(origin: .zero, size: requested)).size
        let maxContent = NSSize(
            width: max(minContent.width, visible.width - max(0, desired.width - requested.width)),
            height: max(minContent.height, visible.height - max(0, desired.height - requested.height)))
        let content = NSSize(
            width: min(max(requested.width, minContent.width), maxContent.width),
            height: min(max(requested.height, minContent.height), maxContent.height))
        let rawSize = frameRectForContentRect(NSRect(origin: .zero, size: content)).size
        let frameSize = NSSize(width: min(rawSize.width, visible.width), height: min(rawSize.height, visible.height))
        let origin: NSPoint
        if let x = geometry?.x, let y = geometry?.y, x.isFinite, y.isFinite {
            origin = NSPoint(x: CGFloat(x), y: primaryTop - CGFloat(y) - frameSize.height)
        } else {
            let anchor = sourceFrame ?? visible
            origin = NSPoint(x: anchor.midX - frameSize.width / 2, y: anchor.midY - frameSize.height / 2)
        }
        return NSRect(
            origin: NSPoint(
                x: min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - frameSize.width)),
                y: min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - frameSize.height))),
            size: frameSize)
    }

    private static func targetScreen(
        for geometry: BrowserQuickWindowGeometry?, primaryTop: CGFloat,
        fallback: (frame: NSRect, visibleFrame: NSRect)?, screens: [(frame: NSRect, visibleFrame: NSRect)]
    ) -> (frame: NSRect, visibleFrame: NSRect)? {
        if let x = geometry?.x, let y = geometry?.y, x.isFinite, y.isFinite {
            let point = NSPoint(x: CGFloat(x), y: primaryTop - CGFloat(y))
            if let match = screens.first(where: { $0.frame.contains(point) }) { return match }
        }
        return fallback ?? screens.first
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
            content: { content($0).environment(\.browserMacWindows, self) }, closed: closed)
        controllers.append(controller)
        controller.place(cascadingFrom: source)
        place?(controller.window)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.present(activation)
    }

    private func forget(_ controller: BrowserMacWindowController) { controllers.removeAll { $0 === controller } }
}
