import SwiftUI

/// A window's way into Private Browsing and out of it, which its scene owns.
///
/// It stays one object while the window shows its browser, so views it is
/// handed to compare equal, as ones with a closure never do, and aren't made
/// again whenever the window is.
@MainActor
final class MobilePrivateBrowsingSwitch {
    let toggle: () -> Void
    /// Opens an address there, or nil inside Private Browsing itself.
    let open: ((URL) -> Void)?

    init(toggle: @escaping () -> Void, open: ((URL) -> Void)?) {
        self.toggle = toggle
        self.open = open
    }
}

/// One window's browser, whose model lives as long as the window shows it.
struct MobileBrowserRootView: View {
    private let dataDeleter: any BrowserSpaceDataDeleting
    private let transientBrowsing: BrowserTransientBrowsingCoordinator
    private let togglePrivateBrowsing: () -> Void
    private let openInPrivateBrowsing: ((URL) -> Void)?
    private let shownPages: Int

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
        togglePrivateBrowsing: @escaping () -> Void,
        openInPrivateBrowsing: ((URL) -> Void)? = nil
    ) {
        self.dataDeleter = dataDeleter
        self.transientBrowsing = transientBrowsing
        self.togglePrivateBrowsing = togglePrivateBrowsing
        self.openInPrivateBrowsing = openInPrivateBrowsing
        shownPages = window.shownPages
        _model = State(
            initialValue: MobileBrowserRootModel(
                browser: browser, pages: pages, spaceAccess: spaceAccess, windowState: windowState,
                startupBehavior: startupBehavior, window: window))
    }

    var body: some View {
        VersoRootView(
            model: model, dataDeleter: dataDeleter, transientBrowsing: transientBrowsing,
            togglePrivateBrowsing: togglePrivateBrowsing, openInPrivateBrowsing: openInPrivateBrowsing
        )
        .onChange(of: shownPages) { model.go(.page) }
        .onChange(of: scenePhase, initial: true) { _, phase in model.sceneDidChange(to: phase) }
    }
}
