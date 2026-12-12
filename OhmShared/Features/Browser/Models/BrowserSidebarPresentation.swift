import SwiftUI

/// Where a window's sidebar is: beside the page, floating over it, or put away.
struct BrowserSidebarPresentation: Hashable, Sendable {
    enum Kinds: Sendable {
        case docked
        case floating
        case collapsed
    }

    static let docked = BrowserSidebarPresentation(kind: .docked, name: "docked", showsSidebar: true)
    static let floating = BrowserSidebarPresentation(kind: .floating, name: "floating", showsSidebar: true)
    static let collapsed = BrowserSidebarPresentation(kind: .collapsed, name: "collapsed", showsSidebar: false)

    let kind: Kinds
    let name: String
    let showsSidebar: Bool
    var reservesSidebarWidth: Bool { kind == .docked }

    private init(kind: Kinds, name: String, showsSidebar: Bool) {
        self.kind = kind
        self.name = name
        self.showsSidebar = showsSidebar
    }

    init(
        columnVisibility: NavigationSplitViewVisibility,
        isFloatingSidebarPresented: Bool,
        isPageFullscreen: Bool = false
    ) {
        guard columnVisibility == .detailOnly || isPageFullscreen else {
            self = .docked
            return
        }
        self = isFloatingSidebarPresented ? .floating : .collapsed
    }
}
