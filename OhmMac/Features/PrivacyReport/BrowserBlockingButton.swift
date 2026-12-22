import SwiftUI

/// The page a popover opened for. Nothing in it owns a second copy of the site's blocking preference.
struct BrowserShieldTarget: Hashable {
    let pageID: UUID
    let spaceID: UUID
    let url: URL
}

struct BrowserBlockingButton: View {
    // MARK: - Variables

    let model: BrowserRootModel
    @State private var isPresented = false

    private var target: BrowserShieldTarget? {
        guard !model.selectedSpaceIsLocked, let space = model.browser.shownSpace,
            model.browser.shownTab?.surface.showsPage == true, let assignment = model.browser.shownTabAssignment,
            let page = model.pages.activePage(matching: assignment),
            let url = page.live.documentURL, url.webScheme != nil, SiteOrigin(url: url) != nil
        else { return nil }
        return BrowserShieldTarget(pageID: page.corePage.id, spaceID: space.id, url: url)
    }

    var isShown: Bool { target != nil }

    var body: some View {
        if let target, let page = model.pages.activePage {
            let core = model.browser.core
            // Observe changes made in Settings and other windows.
            let _ = (core.state.blockingSites, core.state.filterLists)
            let blocks =
                core.state.filterLists.level.blocksContent
                && page.pageEngine.registration.supports(.contentBlocking)
                && OrbitAdBlockAction(core: core, spaceID: target.spaceID, url: target.url)?.isBlocking == true
            Button("Ad Blocker", systemImage: blocks ? "shield.lefthalf.filled" : "shield.slash") {
                isPresented.toggle()
            }
            .labelStyle(.iconOnly)
            .help("Ad Blocker")
            .ohmPopover(isPresented: $isPresented, arrowEdge: .bottom) {
                BrowserBlockingPopover(model: model, page: page, target: target) { isPresented = false }
            }
            .onChange(of: target) { isPresented = false }
        }
    }

    // MARK: - Actions - Popover

    @ViewBuilder
    func popover(close: @escaping () -> Void) -> some View {
        if let target, let page = model.pages.activePage {
            BrowserBlockingPopover(model: model, page: page, target: target, close: close)
        }
    }
}
