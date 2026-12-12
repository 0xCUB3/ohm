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
    private static let reopenedPagesSettle: Duration = .seconds(60)

    private unowned let application: BrowserMacApplication
    unowned let engineHost: any BrowserMacEngineHost
    var engineCredits: String? { engineHost.aboutCredits }

    private var controllers: [BrowserMacWindowController] = []

    var activeBrowserWindow: NSWindow? {
        let browsing = controllers.filter(\.kind.hasWindowModel).map(\.window)
        if let key = NSApp.keyWindow, browsing.contains(where: { $0 === key }) { return key }
        return browsing.first { $0.isMainWindow } ?? browsing.first
    }

    var activeWindowModel: BrowserMacWindowModel? {
        windowModel(showing: NSApp.keyWindow)
    }

    var activeContext: BrowserMacWindowContext? {
        context(showing: NSApp.keyWindow)
    }

    var activeActions: BrowserCommandActions? {
        actions(showing: NSApp.keyWindow)
    }

    var activeQuickWindowActions: BrowserCommandActions? { nil }

    var keyChildParentPageActions: BrowserCommandActions? {
        guard let parent = NSApp.keyWindow?.parent else { return nil }
        return actions(showing: parent)
    }

    var isQuickWindowKey: Bool { false }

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

    private static func reopensPagesAfterQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Ohm quit unexpectedly while reopening your pages.")
        alert.informativeText = String(localized: "Do you want to try to reopen them?")
        alert.addButton(withTitle: String(localized: "Reopen"))
        alert.addButton(withTitle: String(localized: "Don’t Reopen"))
        NSApp.activate(ignoringOtherApps: true)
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

    func closeQuickWindowsWithoutAsking() {}

    private func privateWindowClosed(_ controller: BrowserMacWindowController) {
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
