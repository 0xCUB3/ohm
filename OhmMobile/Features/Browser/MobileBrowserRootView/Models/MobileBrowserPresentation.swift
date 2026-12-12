import CoreGraphics

struct MobileBrowserPresentation: Equatable, Sendable {
    static let regularMinimumWidth: CGFloat = 600

    static let compact = MobileBrowserPresentation(name: "compact", presentsPageOverTabViewer: true, overlayTopPadding: 12)
    static let regular = MobileBrowserPresentation(name: "regular", presentsPageOverTabViewer: false, overlayTopPadding: 12)

    let name: String
    let presentsPageOverTabViewer: Bool
    let overlayTopPadding: CGFloat

    static func fitting(availableWidth: CGFloat) -> MobileBrowserPresentation {
        availableWidth >= regularMinimumWidth ? .regular : .compact
    }

    @MainActor
    func selectTab(on navigation: MobileBrowserNavigationState) {
        if presentsPageOverTabViewer { navigation.presentPageFromTabViewer() }
    }

    @MainActor
    func placeSidebarForTabViewer(on navigation: MobileBrowserNavigationState) {
        if presentsPageOverTabViewer { navigation.dockRegularSidebar() }
    }

    @MainActor
    func prepareForLockedSpace(on navigation: MobileBrowserNavigationState) {
        if presentsPageOverTabViewer {
            navigation.keepLockedSpaceOverCompactPage()
        } else {
            navigation.keepLockedSpaceBesidePage()
        }
    }

    @MainActor
    func adapt(_ navigation: MobileBrowserNavigationState) {
        if !presentsPageOverTabViewer { navigation.leaveNarrowWidth() }
    }

    func dismissesSidebarOnTabSelection(sidebarPresentation: BrowserSidebarPresentation) -> Bool {
        presentsPageOverTabViewer && sidebarPresentation == .floating
    }
}
