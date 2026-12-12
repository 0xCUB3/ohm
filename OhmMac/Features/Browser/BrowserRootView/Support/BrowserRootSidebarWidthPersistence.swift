import CoreGraphics
import Foundation

enum BrowserRootSidebarWidthPersistence {
    static let key = "ohm.sidebar.width"

    static func read() -> CGFloat {
        let raw = UserDefaults.standard.double(forKey: key)
        return raw > 0 ? CGFloat(raw) : BrowserChromeLayout.sidebarIdealWidth
    }

    @MainActor
    static func write(_ width: Double) {
        UserDefaults.standard.set(width, forKey: key)
    }
}
