import WebKit

extension WKWindowFeatures {
    // MARK: - Static Variables

    private static let wantsPopupKey = "_wantsPopup"

    // MARK: - Variables

    /// Whether the page asked for a popup window rather than a tab, as HTML's
    /// "check if a popup window is requested" decides: `popup` itself, or
    /// window features that leave the location bar and toolbar, the menu bar,
    /// resizing, the scroll bars or the status bar off, which any size or
    /// position alone does. WebKit answers it itself; one that does not is
    /// read from the features it exposes.
    private var requestsPopupWindow: Bool {
        if responds(to: NSSelectorFromString(Self.wantsPopupKey)),
            let wantsPopup = value(forKey: Self.wantsPopupKey) as? Bool
        {
            return wantsPopup
        }
        let bars = [toolbarsVisibility, menuBarVisibility, statusBarVisibility, allowsResizing]
        guard (bars + [x, y, width, height]).contains(where: { $0 != nil }) else { return false }
        return bars.contains { $0?.boolValue != true }
    }

    /// A window request carries geometry even when WebKit gives no size or position.
    var popupWindowGeometry: BrowserQuickWindowGeometry? {
        guard requestsPopupWindow else { return nil }
        return BrowserQuickWindowGeometry(
            width: Self.positiveDimension(width),
            height: Self.positiveDimension(height),
            x: Self.finiteCoordinate(x),
            y: Self.finiteCoordinate(y),
            allowsResizing: allowsResizing?.boolValue ?? true
        )
    }

    private static func positiveDimension(_ value: NSNumber?) -> Double? {
        guard let double = value?.doubleValue, double.isFinite, double > 0 else { return nil }
        return double
    }

    private static func finiteCoordinate(_ value: NSNumber?) -> Double? {
        guard let double = value?.doubleValue, double.isFinite else { return nil }
        return double
    }
}
