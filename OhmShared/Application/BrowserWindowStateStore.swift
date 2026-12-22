import Foundation
import Observation

/// One window's layout: its sidebar, which this device keeps in `layouts`,
/// and the split columns the core keeps for the window `browser` presents.
@Observable
@MainActor
final class BrowserWindowStateStore {
    private(set) var state: BrowserWindowState
    @ObservationIgnored private let layouts: BrowserWindowLayouts
    @ObservationIgnored private let browser: BrowserStore

    var id: UUID { state.id }
    var sidebarIsPresented: Bool? { state.sidebarIsPresented }

    init(id: UUID, browser: BrowserStore, layouts: BrowserWindowLayouts) {
        self.layouts = layouts
        self.browser = browser
        state = layouts.layout(for: id) ?? BrowserWindowState(id: id)
    }

    func captureSidebar(isPresented: Bool) {
        guard state.sidebarIsPresented != isPresented else { return }
        state.sidebarIsPresented = isPresented
        layouts.save(state)
    }

    func captureSplitLayout(fractions: [Double], for groupID: UUID, expectedMembers: [UUID]) {
        browser.resizeSplitColumns(fractions, for: groupID, expectedMembers: expectedMembers)
    }

    func removePersistedState() {
        layouts.remove(id: id)
    }
}
