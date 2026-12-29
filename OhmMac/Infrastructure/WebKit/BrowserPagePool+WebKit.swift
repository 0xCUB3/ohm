import Foundation
import WebKit

/// The pool's WebKit hosting that only a Mac window does: the hosted web
/// notifications its bridges post. What every page owner does with WebKit
/// lives in `BrowserPageOwner`.
extension BrowserPagePool {
    // MARK: - Actions - Script message routing

    /// Routes a message received by a shared popup content controller to the
    /// page whose web view actually authored it.
    func routeHostedWebNotificationMessage(_ message: WKScriptMessage) {
        residentPage(sending: message)?.receiveHostedWebNotificationMessage(message)
    }

    // MARK: - Actions - Extension window

    var extensionWindowFrame: CGRect { presentationWindow?.frame ?? .null }
    var extensionWindowScreenFrame: CGRect { presentationWindow?.screen?.frame ?? .null }
    @available(macOS 15.4, *)
    var extensionWindowState: WKWebExtension.WindowState {
        guard let window = presentationWindow else { return .normal }
        return window.isMiniaturized ? .minimized : window.styleMask.contains(.fullScreen) ? .fullscreen : .normal
    }
    func focusExtensionWindow() { presentationWindow?.makeKeyAndOrderFront(nil) }
}
