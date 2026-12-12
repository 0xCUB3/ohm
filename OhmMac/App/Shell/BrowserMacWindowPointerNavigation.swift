import AppKit

enum BrowserSidebarMouseButtonAction: Equatable, Sendable {
    case back
    case forward

    init?(buttonNumber: Int) {
        switch buttonNumber {
        case 3: self = .back
        case 4: self = .forward
        default: return nil
        }
    }

    init?(swipeDeltaX: CGFloat) {
        if swipeDeltaX > 0 {
            self = .back
        } else if swipeDeltaX < 0 {
            self = .forward
        } else {
            return nil
        }
    }

    var spaceDirection: AdjacentDirection {
        switch self {
        case .back: .previous
        case .forward: .next
        }
    }
}

@MainActor
protocol BrowserMacWindowPointerNavigation: AnyObject {
    func takePress(_ action: BrowserSidebarMouseButtonAction, at event: NSEvent) -> Bool
    func navigate(_ action: BrowserSidebarMouseButtonAction, swipedAt event: NSEvent) -> Bool
}
