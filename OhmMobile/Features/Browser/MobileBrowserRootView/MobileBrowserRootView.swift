import SwiftUI

/// One window's browser, whose model lives as long as the window shows it.
struct MobileBrowserRootView: View {
    private let dataDeleter: any BrowserSpaceDataDeleting
    private let transientBrowsing: BrowserTransientBrowsingCoordinator
    private let togglePrivateBrowsing: () -> Void

    @State private var model: MobileBrowserRootModel
    @Environment(\.scenePhase) private var scenePhase

    init(
        browser: BrowserStore,
        pages: MobileBrowserPageStore,
        dataDeleter: any BrowserSpaceDataDeleting,
        transientBrowsing: BrowserTransientBrowsingCoordinator,
        spaceAccess: BrowserSpaceAccessController,
        windowState: BrowserWindowStateStore,
        startupBehavior: StartupBehavior,
        window: MobileBrowserWindowContext,
        togglePrivateBrowsing: @escaping () -> Void
    ) {
        self.dataDeleter = dataDeleter
        self.transientBrowsing = transientBrowsing
        self.togglePrivateBrowsing = togglePrivateBrowsing
        _model = State(
            initialValue: MobileBrowserRootModel(
                browser: browser, pages: pages, spaceAccess: spaceAccess, windowState: windowState,
                startupBehavior: startupBehavior, window: window))
    }

    var body: some View {
        OrbitMobileShellView(
            model: model, dataDeleter: dataDeleter, transientBrowsing: transientBrowsing,
            togglePrivateBrowsing: togglePrivateBrowsing
        )
        .onChange(of: scenePhase, initial: true) { _, phase in model.sceneDidChange(to: phase) }
    }
}
