import CoreGraphics

struct MobileBrowserPresentation: Equatable, Sendable {
    static let regularMinimumWidth: CGFloat = 600

    static let compact = MobileBrowserPresentation(name: "compact", presentsPageOverTabViewer: true)
    static let regular = MobileBrowserPresentation(name: "regular", presentsPageOverTabViewer: false)

    let name: String
    let presentsPageOverTabViewer: Bool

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
}
