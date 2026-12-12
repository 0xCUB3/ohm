import SwiftUI

struct MobileBrowserRootView: View {
    private let dataDeleter: any BrowserSpaceDataDeleting
    private let transientBrowsing: BrowserTransientBrowsingCoordinator
    private let suspendsCompactPagePresentation: Bool
    /// Whether the browser holds back its launch, opening nothing, as it does
    /// while it comes up behind a first launch's setup.
    private let holdsStartup: Bool
    /// Whether the page the browser opens on rises over setup as setup hands
    /// over to it.
    private let presentsPageOverSetup: Bool
    private let togglePrivateBrowsing: () -> Void
    private let closePrivateBrowsing: () -> Void

    @State private var model: MobileBrowserRootModel
    @Environment(\.scenePhase) private var scenePhase

    init(
        browser: BrowserStore,
        pages: MobileBrowserPageStore,
        dataDeleter: any BrowserSpaceDataDeleting,
        navigation: MobileBrowserNavigationState,
        transientBrowsing: BrowserTransientBrowsingCoordinator,
        spaceAccess: BrowserSpaceAccessController = BrowserSpaceAccessController(),
        windowState: BrowserWindowStateStore? = nil,
        suspendsCompactPagePresentation: Bool = false,
        holdsStartup: Bool = false,
        presentsPageOverSetup: Bool = false,
        startupBehavior: StartupBehavior = .showStartPage,
        togglePrivateBrowsing: @escaping () -> Void,
        closePrivateBrowsing: @escaping () -> Void
    ) {
        self.dataDeleter = dataDeleter
        self.transientBrowsing = transientBrowsing
        self.suspendsCompactPagePresentation = suspendsCompactPagePresentation
        self.holdsStartup = holdsStartup
        self.presentsPageOverSetup = presentsPageOverSetup
        self.togglePrivateBrowsing = togglePrivateBrowsing
        self.closePrivateBrowsing = closePrivateBrowsing
        let fallbackWidth =
            windowState?.sidebarWidth.map { CGFloat($0) }
            ?? BrowserSidebarWidthPreference.value(
                forKey: MobileBrowserRootPreferences.adaptiveSidebarWidthKey,
                default: MobileBrowserRootLayout.defaultRegularSidebarWidth
            )
        _model = State(
            initialValue: MobileBrowserRootModel(
                browser: browser,
                pages: pages,
                navigation: navigation,
                spaceAccess: spaceAccess,
                windowState: windowState,
                startupBehavior: startupBehavior,
                persistedSidebarWidth:
                    windowState?.sidebarWidth.map { CGFloat($0) }
                    ?? fallbackWidth
            )
        )
    }

    var body: some View {
        OrbitMobileShellView(
            model: model,
            dataDeleter: dataDeleter,
            transientBrowsing: transientBrowsing,
            suspendsCompactPagePresentation: suspendsCompactPagePresentation,
            holdsStartup: holdsStartup,
            togglePrivateBrowsing: togglePrivateBrowsing,
            closePrivateBrowsing: closePrivateBrowsing
        )
        .onChange(of: scenePhase, initial: true) { _, phase in model.sceneDidChange(to: phase) }
    }
}
