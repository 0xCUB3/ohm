import AppKit
import Observation
import SwiftUI

enum SiteControlsPage: Equatable, Sendable {
    case overview
    case qrCode
    case translate
    case permissions
    case siteData
    case downloads
    case connection
}

enum BrowserCommandPaletteMode: Equatable, Sendable {
    case newTab
    case commandBar
    case editLocation(String)
    case ask(attachingPage: Bool)

    var startsInAskMode: Bool {
        if case .ask = self { return true }
        return false
    }

    var initialQuery: String {
        if case .editLocation(let text) = self { return text }
        return ""
    }
}

struct BrowserCommandPaletteAskSwitchRequest: Equatable, Sendable {
    let id: Int
    let isAsk: Bool
    let attachPage: Bool
}

struct BrowserSiteControlsRequest: Equatable {
    let page: ObjectIdentifier
    let destination: SiteControlsPage
    let id = UUID()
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

    var isFloatingSidebarPresented: Bool {
        get { observed(\.isFloatingSidebarPresentedStorage, as: \.isFloatingSidebarPresented) }
        set { publish(newValue, into: \.isFloatingSidebarPresentedStorage, as: \.isFloatingSidebarPresented) }
    }
    @ObservationIgnored private var isFloatingSidebarPresentedStorage = false

    private(set) var commandPaletteMode: BrowserCommandPaletteMode? {
        get { observed(\.commandPaletteModeStorage, as: \.commandPaletteMode) }
        set { publish(newValue, into: \.commandPaletteModeStorage, as: \.commandPaletteMode) }
    }
    @ObservationIgnored private var commandPaletteModeStorage: BrowserCommandPaletteMode?
    private(set) var isPaletteInAskMode = false
    private(set) var askModeSwitchRequest: BrowserCommandPaletteAskSwitchRequest?
    private(set) var siteControlsRequest: BrowserSiteControlsRequest?
    private(set) var startPageFocusRequest = 0
    private(set) var spaceShortcutSidebarRequest = 0
    var isAskDrawerPresented = false
    private(set) var askDrawerToggleRequest = 0

    var isCommandPalettePresented: Bool { commandPaletteMode != nil }

    var isEditingLocation: Bool {
        guard case .editLocation = commandPaletteMode else { return false }
        return true
    }

    var isAsking: Bool {
        isCommandPalettePresented && isPaletteInAskMode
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

    func requestToggleAskDrawer() {
        askDrawerToggleRequest &+= 1
    }

    func presentUtility(_ surface: BrowserUtilitySurface) {}
    func toggleUtility(_ surface: BrowserUtilitySurface) {}
    func handleWebContentInteraction() {}

    func openLocation(_ address: String = "") {
        open(.editLocation(address))
    }

    func toggleLocation(_ address: String) {
        if isEditingLocation {
            dismissCommandPalette()
        } else {
            openLocation(address)
        }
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
            isPaletteInAskMode = true
            askModeSwitchRequest = BrowserCommandPaletteAskSwitchRequest(
                id: nextID, isAsk: true, attachPage: attachingPage)
            return
        }
        open(.ask(attachingPage: attachingPage))
    }

    func toggleAsk(attachingPage: Bool) {
        if isAsking {
            dismissCommandPalette()
        } else {
            openAsk(attachingPage: attachingPage)
        }
    }

    func setPaletteAskMode(_ isAsk: Bool) {
        guard isCommandPalettePresented else { return }
        isPaletteInAskMode = isAsk
    }

    private func open(_ mode: BrowserCommandPaletteMode) {
        isPaletteInAskMode = mode.startsInAskMode
        askModeSwitchRequest = nil
        commandPaletteMode = mode
    }

    func openNewTab(isStartPageSelected: Bool) {
        if isCommandPalettePresented, !isStartPageSelected {
            dismissCommandPalette()
            return
        }
        guard isStartPageSelected else {
            presentCommandPalette()
            return
        }
        commandPaletteMode = nil
        startPageFocusRequest &+= 1
    }

    func requestSpaceShortcutSidebar() {
        spaceShortcutSidebarRequest &+= 1
    }

    func dismissCommandPalette() {
        isPaletteInAskMode = false
        askModeSwitchRequest = nil
        commandPaletteMode = nil
    }

    func requestSiteControls(_ destination: SiteControlsPage, for page: BrowserPage) {
        siteControlsRequest = BrowserSiteControlsRequest(page: ObjectIdentifier(page), destination: destination)
    }

    func takeSiteControlsRequest(for page: BrowserPage) -> SiteControlsPage? {
        guard let request = siteControlsRequest, request.page == ObjectIdentifier(page) else { return nil }
        siteControlsRequest = nil
        return request.destination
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
