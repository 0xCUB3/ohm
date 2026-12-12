import Foundation
import Observation

@Observable @MainActor
final class MobileBrowserSettingsPresentation {
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let navigation: MobileBrowserNavigationState
    let spaceAccess: BrowserSpaceAccessController
    private(set) var sheetAssignment: BrowserSpaceRuntimeAssignment?
    private(set) var showsSheet = false
    private(set) var initialSection: OrbitSettingsView.SectionID = .general

    init(
        browser: BrowserStore, pages: MobileBrowserPageStore,
        navigation: MobileBrowserNavigationState, spaceAccess: BrowserSpaceAccessController
    ) {
        self.browser = browser
        self.pages = pages
        self.navigation = navigation
        self.spaceAccess = spaceAccess
    }

    func adapt(to layout: MobileBrowserPresentation) {
        reconcile()
    }

    func open(section: OrbitSettingsView.SectionID = .general) {
        guard let space = browser.shownSpace, !spaceAccess.isLocked(space) else { return }
        initialSection = section
        sheetAssignment = BrowserSpaceRuntimeAssignment(space: space)
        showsSheet = true
    }

    func open(at destination: BrowserSettingsDestination) {
        open(section: OrbitSettingsView.SectionID.from(destination))
    }

    @discardableResult
    func present(matching assignment: BrowserTabRuntimeAssignment) -> Bool {
        open()
        return showsSheet
    }

    @discardableResult
    func routeSelectedSettingsAction() -> Bool { false }

    func reconcile() {
        guard showsSheet else { return }
        guard let sheetAssignment,
            browser.selectedUnlockedSpace(matching: sheetAssignment, accessController: spaceAccess) != nil
        else {
            dismissSheet()
            return
        }
    }

    func dismissSheet() {
        showsSheet = false
        sheetAssignment = nil
    }
}
