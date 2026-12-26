import AppKit
import SwiftUI

struct BrowserMacWindowScene: View {
    private static var didScheduleLaunchCleanup = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.browserMacWindows) private var windows

    let model: BrowserMacWindowModel
    let coordinator: BrowserMacWindowCoordinator
    @State private var closed = false
    var id: UUID { model.id }
    var browser: BrowserStore { model.browser }
    var pages: BrowserPagePool { model.pages }
    var chrome: BrowserChromeState { model.chrome }
    var transientBrowsing: BrowserTransientBrowsingCoordinator { model.transientBrowsing }
    var windowState: BrowserWindowStateStore { model.windowState }
    private let pagePoolRegistry: BrowserPagePoolRegistry
    private let spaceAccess: BrowserSpaceAccessController
    private let startupBehavior: StartupBehavior
    private let shortcuts: BrowserShortcutStore?
    private let softwareUpdates: BrowserSoftwareUpdateService

    init(
        model: BrowserMacWindowModel,
        coordinator: BrowserMacWindowCoordinator,
        pagePoolRegistry: BrowserPagePoolRegistry,
        spaceAccess: BrowserSpaceAccessController,
        startupBehavior: StartupBehavior,
        shortcuts: BrowserShortcutStore? = nil,
        softwareUpdates: BrowserSoftwareUpdateService
    ) {
        self.model = model
        self.coordinator = coordinator
        self.pagePoolRegistry = pagePoolRegistry
        self.spaceAccess = spaceAccess
        self.startupBehavior = startupBehavior
        self.shortcuts = shortcuts
        self.softwareUpdates = softwareUpdates
    }

    var body: some View {
        BrowserRootView(
            browser: browser,
            pages: pages,
            chrome: chrome,
            transientBrowsing: transientBrowsing,
            spaceAccess: spaceAccess,
            windowState: windowState,
            startupBehavior: startupBehavior,
            shortcuts: shortcuts
        )
        .frame(
            idealWidth: BrowserMacWindowKind.browserContentSize.width,
            maxWidth: .infinity,
            minHeight: BrowserMacWindowKind.browserMinimumContentSize.height,
            idealHeight: BrowserMacWindowKind.browserContentSize.height,
            maxHeight: .infinity
        )
        .accessibilityElement(children: .contain)
        .environment(\.browserPagePresentationWindowID, id)
        .background(
            BrowserMacWindowAttachment(
                prepare: { coordinator.preparePresentation($0, for: id) },
                attach: { window in
                    guard coordinator.attach(window, to: id) else { return }
                    activateWindow()
                    pages.setWindowFocused(window.isKeyWindow)
                },
                focusChanged: { focused in
                    pages.setWindowFocused(focused)
                },
                close: closeWindowRuntime)
        )
        .onAppear(perform: activateWindow)
        .modifier(
            BrowserHandoff(
                browser: browser, access: spaceAccess, isActive: scenePhase == .active && pages.isWindowFocused)
        )
        .modifier(BrowserTemporaryWorkspaceReconciliation(coordinator: coordinator))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            spaceAccess.lockAll(sceneWentInactive: true)
        }
        .onDisappear(perform: closeWindowRuntime)
        .task {
            guard !Self.didScheduleLaunchCleanup else { return }
            Self.didScheduleLaunchCleanup = true
            // Let the first window paint before scanning pending WebKit data stores.
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await BrowserDeferredWebsiteDataStoreCleanup.cleanupPendingStores()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // Launch already ran the initial sweep; defer the active-scene sweep past first paint.
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            await browser.sweepExpiredBrowsingDataWhileSceneIsActive()
        }
        .onChange(of: chrome.columnVisibility, initial: true) { _, visibility in
            windowState.captureSidebar(isPresented: visibility != .detailOnly)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                activateWindow()
            } else {
                flushPendingPersistence()
            }
        }
    }

    private func activateWindow() {
        softwareUpdates.applicationDidBecomeActive()
        pagePoolRegistry.register(pages, browser: browser, for: id)
    }

    private func closeWindowRuntime() {
        guard !closed else { return }
        closed = true
        pagePoolRegistry.unregister(pages, for: id)
        flushPendingPersistence()
        coordinator.closeWindow(id)
    }

    private func flushPendingPersistence() {
        pages.archiveResidentTabStates()
        Task {
            await browser.flushPendingSyncPersistence()
            await pages.flushPendingTabStateWrites()
            await browser.core.engines.flushPersistentData()
        }
    }
}

private struct BrowserTemporaryWorkspaceReconciliation: ViewModifier {
    let coordinator: BrowserMacWindowCoordinator

    func body(content: Content) -> some View {
        content.onChange(of: coordinator.browser.sessionRevision) {
            coordinator.reconcileTemporaryWorkspaces()
        }
    }
}
