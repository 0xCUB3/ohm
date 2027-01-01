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
    @State var model: MobileBrowserRootModel
    let dataDeleter: any BrowserSpaceDataDeleting
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let shownPages: Int
    let togglePrivateBrowsing: () -> Void
    let openInPrivateBrowsing: ((URL) -> Void)?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VersoRootView(
            model: model, dataDeleter: dataDeleter, transientBrowsing: transientBrowsing,
            togglePrivateBrowsing: togglePrivateBrowsing, openInPrivateBrowsing: openInPrivateBrowsing
        )
        .onChange(of: shownPages) { model.go(.page) }
        .onChange(of: scenePhase, initial: true) { _, phase in model.sceneDidChange(to: phase) }
    }
}
