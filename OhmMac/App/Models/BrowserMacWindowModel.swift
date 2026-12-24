import AppKit
import Observation
import SwiftUI

@Observable
@MainActor
final class BrowserMacWindowModel {
    let request: BrowserMacWindowRequest
    let browser: BrowserStore
    let pages: BrowserPagePool
    let chrome: BrowserChromeState
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let windowState: BrowserWindowStateStore
    let closeGate: BrowserWindowCloseGate
    @ObservationIgnored weak var window: NSWindow?

    var id: UUID { request.id }
    var isTemporary: Bool { request.kind == .temporary }

    init(
        request: BrowserMacWindowRequest, browser: BrowserStore, pages: BrowserPagePool,
        transientBrowsing: BrowserTransientBrowsingCoordinator, windowState: BrowserWindowStateStore,
        utilityDefaults: UserDefaults?
    ) {
        self.request = request
        self.browser = browser
        self.pages = pages
        self.transientBrowsing = transientBrowsing
        self.windowState = windowState
        pages.isPeekOpen = { [weak transientBrowsing, weak browser] request in
            guard let browser, request.isSelected(in: browser) else { return false }
            return transientBrowsing?.presentationPhase(for: request) == .committed
        }
        pages.dismissPeek = { [weak transientBrowsing] request in
            let reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reducesMotion ? nil : .spring(response: 0.24, dampingFraction: 0.9)) {
                if !reducesMotion, transientBrowsing?.closePeekIntoSource(request) == true { return }
                _ = transientBrowsing?.dismissPeek(request)
            }
        }
        closeGate = BrowserWindowCloseGate(core: browser.core) { [windowID = browser.windowID] in
            PrepareToCloseWindows(requestID: UUID(), windowIDs: [windowID])
        }
        chrome = BrowserChromeState(
            sidebarIsPresented: windowState.sidebarIsPresented ?? BrowserTabLayout.preferred.showsSidebar)
    }
}
