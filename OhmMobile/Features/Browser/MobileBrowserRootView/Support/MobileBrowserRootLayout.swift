import CoreGraphics

enum MobileBrowserRootLayout {
    static let defaultRegularSidebarWidth: CGFloat = 240
    static let resizeHandleOverlap: CGFloat = 8
    static let displayEdgeMargin: CGFloat = 20
    static let displayCornerClearance: CGFloat = 40
    static let compactOverlayTopPadding: CGFloat = 12
    static let regularOverlayTopPadding: CGFloat = 18
}

enum MobileBrowserRootPreferences {
    static let adaptiveSidebarWidthKey = "ohm.sidebar.width.ipad"
}
