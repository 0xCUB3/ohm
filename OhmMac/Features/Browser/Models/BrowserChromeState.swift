import AppKit
import Observation
import SwiftUI

enum BrowserCommandPaletteMode: Equatable, Sendable {
    case newTab
    case commandBar
    case history
    case editLocation(String)
    case ask(attachingPage: Bool)
}

/// What a window's Ask sidebar is asked to do.
enum BrowserAskDrawerRequest: Equatable {
    case toggle
    case show(UUID)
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
    private(set) var paletteRevision = 0
    private(set) var askModeSwitchRequest: BrowserCommandPaletteAskSwitchRequest?
    var isDownloadsPresented = false
    /// The download shown in Quick Look, which goes when its Space locks or another shows.
    var downloadPreviewURL: URL?
    var isAskDrawerPresented = false
    /// The page's picture that grows into its place as a card opens it.
    var openingPicture: OrbitOpeningPicture.Source?
    /// The chat the sidebar shows beside the page now.
    var askDrawerThreadID: UUID?
    /// What the window's sidebar is to do next, which it takes once it can.
    var askDrawerRequest: BrowserAskDrawerRequest?

    var isCommandPalettePresented: Bool { commandPaletteMode != nil }

    var isEditingLocation: Bool {
        guard case .editLocation = commandPaletteMode else { return false }
        return true
    }

    init(sidebarIsPresented: Bool = true) {
        columnVisibilityStorage = sidebarIsPresented ? .all : .detailOnly
    }

    func hideSidebar() {
        columnVisibility = .detailOnly
    }

    func showSidebar() {
        columnVisibility = .all
    }

    func openLocation(_ address: String = "") {
        open(.editLocation(address))
    }

    func showHistory() {
        open(.history)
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
        pages.select()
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

    func showPageZoomFeedback(_ label: String) {
        showNotice(.pageZoom(label))
    }
}

extension BrowserChromeState: BrowserStoreFirstObservable {}
