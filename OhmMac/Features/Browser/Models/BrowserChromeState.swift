import AppKit
import Observation
import SwiftUI

enum BrowserCommandPaletteMode: Equatable, Sendable {
    case newTab
    case commandBar
    case editLocation(String)
    case ask(attachingPage: Bool)
}

/// What a window's Ask sidebar is asked to do.
enum BrowserAskDrawerRequest: Equatable {
    case toggle
    case show(UUID)
}

/// What a window's shell is asked to do by its menus, keys, palette and pages.
enum BrowserShellRequest: Equatable {
    /// Goes to the Agents tab of the window's Space, or back from it.
    case toggleAgents
    case toggleReaderFocus
    case toggleDeviceDock
    /// Has Ask look at a page that failed, or opens Health where Ask can't.
    case fixSite
}

/// Asks the open command palette to become a question for Ask.
struct BrowserCommandPaletteAskSwitchRequest: Equatable, Sendable {
    let id: Int
    let attachPage: Bool
}

@Observable
@MainActor
final class BrowserChromeState {
    let notices = BrowserNotices()
    var columnVisibility: NavigationSplitViewVisibility {
        get { observed(\.columnVisibilityStorage, as: \.columnVisibility) }
        set { publish(newValue, into: \.columnVisibilityStorage, as: \.columnVisibility) }
    }
    @ObservationIgnored private var columnVisibilityStorage: NavigationSplitViewVisibility

    private(set) var commandPaletteMode: BrowserCommandPaletteMode? {
        get { observed(\.commandPaletteModeStorage, as: \.commandPaletteMode) }
        set { publish(newValue, into: \.commandPaletteModeStorage, as: \.commandPaletteMode) }
    }
    @ObservationIgnored private var commandPaletteModeStorage: BrowserCommandPaletteMode?
    /// Counts how often the sidebar was asked to open or close, which the window's shell does.
    private(set) var sidebarToggles = 0
    private(set) var paletteRevision = 0
    private(set) var askModeSwitchRequest: BrowserCommandPaletteAskSwitchRequest?
    var isDownloadsPresented = false
    var isHistoryPresented = false
    /// The report the window's sheet shows.
    var problemReport: ProblemReportDraft?
    /// Opens a download in the window's Quick Look panel, or nil to close it.
    @ObservationIgnored var previewDownload: ((URL?) -> Void)?
    var isAskDrawerPresented = false
    /// Whether the window's Agents tab lists its chats beside the one it shows, or nil where it has no room to.
    var showsChatList: Bool?
    /// What the window's sidebar is to do next, which it takes once it can.
    var askDrawerRequest: BrowserAskDrawerRequest?
    /// What the window's shell is to do next, which takes it at once.
    var shellRequest: BrowserShellRequest?

    var isCommandPalettePresented: Bool { commandPaletteMode != nil }

    var isEditingLocation: Bool {
        guard case .editLocation = commandPaletteMode else { return false }
        return true
    }

    init(sidebarIsPresented: Bool = true) {
        columnVisibilityStorage = sidebarIsPresented ? .all : .detailOnly
    }

    func dismissDownloadPreview() { previewDownload?(nil) }

    func toggleSidebar() { sidebarToggles &+= 1 }

    /// Whether the sidebar a window laid out as `layout` has now is open, or nil where it has none. Vertical tabs lie in
    /// the window's own, and the other layouts have only the Agents tab's.
    func showsSidebar(in layout: BrowserTabLayout, onAgents: Bool) -> Bool? {
        layout.showsSidebar ? columnVisibility != .detailOnly : onAgents ? showsChatList : nil
    }

    func openLocation(_ address: String = "") {
        open(.editLocation(address))
    }

    func showHistory() {
        if isCommandPalettePresented {
            dismissCommandPalette()
        }
        isHistoryPresented = true
    }

    func presentCommandPalette() {
        open(.newTab)
    }

    func toggleCommandBar() {
        if isCommandPalettePresented {
            dismissCommandPalette()
        } else {
            open(.commandBar)
        }
    }

    func openAsk(attachingPage: Bool) {
        if isCommandPalettePresented {
            let nextID = (askModeSwitchRequest?.id ?? 0) &+ 1
            askModeSwitchRequest = BrowserCommandPaletteAskSwitchRequest(
                id: nextID, attachPage: attachingPage)
            return
        }
        open(.ask(attachingPage: attachingPage))
    }

    private func open(_ mode: BrowserCommandPaletteMode) {
        askModeSwitchRequest = nil
        commandPaletteMode = mode
        paletteRevision &+= 1
    }

    func openNewTab(in browser: BrowserStore, pages: BrowserPagePool, spaceAccess: BrowserSpaceAccessController) {
        guard let space = browser.shownSpace, !spaceAccess.isLocked(space),
            browser.openNewTab() != nil
        else { return }
        pages.leavePagePresentation()
        openLocation()
    }

    func dismissCommandPalette() {
        askModeSwitchRequest = nil
        commandPaletteMode = nil
        paletteRevision &+= 1
    }

    func showNotice(_ notice: BrowserNotice) {
        notices.show(notice)
    }

    func showURLCopiedFeedback() {
        showNotice(.urlCopied)
    }

    func showPageZoomFeedback(_ zoom: CGFloat, defaultZoom: CGFloat, reset: @escaping @MainActor () -> Void) {
        showNotice(.pageZoom(zoom, defaultZoom: defaultZoom, reset: reset))
    }
}

extension BrowserChromeState: BrowserStoreFirstObservable {}
