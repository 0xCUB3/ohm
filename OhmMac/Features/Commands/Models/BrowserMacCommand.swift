import AppKit
import SwiftUI

/// Mac shell execution descriptor for one core command, shared by menus, keys, and the palette.
@MainActor
struct BrowserMacCommand {
    // MARK: - Static Variables

    static let newWindow = cmd(
        .newWindow, withoutWindow: .always { $0.openNewWindow(beside: nil) }
    ) { $0.openNewWindow() }
    static let newBlankWindow = cmd(.newBlankWindow) { $0.openBlankWindow() }
    static let newQuickWindow = cmd(.newQuickWindow, withoutWindow: .always { $0.openNewQuickWindow() }) {
        $0.openQuickWindow()
    }
    static let newTab = cmd(.newTab, palette: true) { $0.openNewTab() }
    static let openLocation = cmd(.openLocation, palette: true) { $0.openLocation() }
    static let toggleCommandBar = cmd(.toggleCommandBar, palette: true) { $0.chrome.toggleCommandBar() }
    static let openFile = cmd(.openFile, { $0.supportsEngineCapability(.localFiles) }, { $0.openFile() })
    static let newPrivateWindow = cmd(.newPrivateWindow, withoutWindow: .always { $0.openPrivateWindow() }) {
        $0.openPrivateWindow()
    }
    static let closeTabOrWindow = cmd(.closeTabOrWindow, withoutWindow: .closesKeyWindow, palette: true) {
        $0.closeTabOrWindow()
    }
    static let closeWindow = cmd(.closeWindow, withoutWindow: .closesKeyWindow) { $0.closeKeyWindow() }
    static let back = page(.back, { $0.commandPage?.live.canGoBack == true }, { $0.commandPage?.goBack() })
    static let forward = page(
        .forward, { $0.commandPage?.live.canGoForward == true }, { $0.commandPage?.goForward() })
    static let reloadPage = page(.reloadPage) { $0.reload(.standard) }
    static let stopLoading = page(
        .stopLoading, { $0.commandPage?.live.isLoading == true }, { $0.commandPage?.stopLoading() })
    static let reloadFromOrigin = page(.reloadFromOrigin) { $0.reload(.fromOrigin) }
    static let toggleSelectedTabPinned = cmd(
        .toggleSelectedTabPinned, title: { $0.browser.shownTab?.placement == .pinned ? "Unpin Tab" : "Pin Tab" },
        { $0.toggleSelectedTabPinned() })
    static let toggleSelectedTabSaved = cmd(
        .toggleSelectedTabSaved, title: { $0.browser.shownTab?.placement == .saved ? "Unsave Tab" : "Save Tab" },
        { $0.toggleSelectedTabSaved() })
    static let returnToSavedAddress = cmd(
        .returnToSavedAddress, { $0.browser.shownTab?.isAwayFromSavedAddress == true },
        { $0.returnSelectedTabToSavedAddress() })
    static let duplicateTab = cmd(.duplicateTab) { $0.duplicateSelectedTab() }
    static let reopenClosedTab = cmd(.reopenClosedTab) { $0.reopenClosedTab() }
    static let clearOtherTabs = cmd(.clearOtherTabs) { $0.clearCurrentTabs(keepingShownTab: true) }
    static let clearAllTabs = cmd(.clearAllTabs) { $0.clearCurrentTabs(keepingShownTab: false) }
    static let archiveTab = cmd(.archiveTab) { $0.archiveSelectedTab() }
    static let previousTab = cmd(.previousTab) { $0.selectPreviousTab() }
    static let nextTab = cmd(.nextTab) { $0.selectNextTab() }
    static let mostRecentTab = cmd(.mostRecentTab) { $0.selectMostRecentTab() }
    static let mostRecentTabBackward = cmd(.mostRecentTabBackward) { $0.selectLeastRecentTab() }
    static let splitWithNextTab = cmd(.splitWithNextTab) { $0.splitWithNextTab() }
    static let focusNextSplitCard = cmd(.focusNextSplitCard) { $0.focusAdjacentSplitCard(offset: 1) }
    static let focusPreviousSplitCard = cmd(.focusPreviousSplitCard) { $0.focusAdjacentSplitCard(offset: -1) }
    static let removeTabFromSplit = cmd(.removeTabFromSplit) { $0.removeSelectedTabFromSplit() }
    static let separateSplitTabs = cmd(.separateSplitTabs) { $0.separateSplitTabs() }
    static let moveSplitCardLeft = cmd(
        .moveSplitCardLeft, { $0.canMoveFocusedSplitCard(.left) }, { $0.moveFocusedSplitCard(.left) })
    static let moveSplitCardRight = cmd(
        .moveSplitCardRight, { $0.canMoveFocusedSplitCard(.right) }, { $0.moveFocusedSplitCard(.right) })
    static let previousSpace = cmd(.previousSpace) { $0.selectPreviousSpace() }
    static let nextSpace = cmd(.nextSpace) { $0.selectNextSpace() }
    static let toggleReaderMode = page(
        .toggleReaderMode, { $0.supportsPageCapability(.reader) && $0.shownPage?.readerModeState.canToggle == true },
        title: { ($0.shownPage?.readerModeState ?? .unavailable).actionTitle }, { $0.shownPage?.toggleReaderMode() })
    static let togglePictureInPicture = page(
        .togglePictureInPicture, { $0.pictureInPicture?.canTogglePictureInPicture == true },
        title: { $0.pictureInPicture?.isPictureInPictureActive == true ? "Hide Picture in Picture" : nil },
        { $0.togglePictureInPicture() })
    static let toggleContentBlocking = page(
        .toggleContentBlocking, { $0.supportsEngineCapability(.contentBlocking) && $0.siteContentBlocking != nil },
        title: { $0.contentBlockingActionTitle }, { $0.toggleContentBlocking() })
    static let blockElement = page(
        .blockElement,
        {
            $0.supportsEngineCapability(.contentBlocking) && $0.commandPageShowsSite
                && $0.browser.core.state.filterLists.isOn
        }, { $0.blockElement() })
    static let showBlockedElements = page(
        .showBlockedElements,
        { $0.supportsEngineCapability(.contentBlocking) && $0.commandPageBlockedElements.exist },
        { $0.showBlockedElements() })
    static let findInPage = page(.findInPage, { $0.canFind }, { $0.presentFind() })
    static let findNext = page(.findNext, { $0.canFindAgain }, { $0.commandPage?.findAgain(.forward) })
    static let findPrevious = page(.findPrevious, { $0.canFindAgain }, { $0.commandPage?.findAgain(.backward) })
    static let zoomIn = page(.zoomIn, { $0.canZoom }, { $0.zoomIn() })
    static let zoomOut = page(.zoomOut, { $0.canZoom }, { $0.zoomOut() })
    static let actualSize = page(.actualSize, { $0.canZoom }, { $0.resetZoom() })
    static let copyPageLink = page(.copyPageLink, { $0.hasCommandPage }, { $0.copyPageLink() })
    static let copyPageLinkAsMarkdown = page(
        .copyPageLinkAsMarkdown, { $0.hasCommandPage }, { $0.copyPageLinkAsMarkdown() })
    static let copyPageTitle = page(
        .copyPageTitle, { $0.commandPage?.live.title.isEmpty == false }, { $0.copyPageTitle() })
    static let showPageQRCode = page(.showPageQRCode, { _ in false }, offered: false, { _ in })
    static let openPageInPrivateWindow = page(
        .openPageInPrivateWindow, { $0.hasCommandPage && !$0.browser.isPrivateBrowsing && $0.windows != nil },
        { $0.openPageInPrivateWindow() })
    static let sharePage = page(.sharePage, { $0.hasCommandPage }, { $0.commandPage?.sharePage() })
    static let exportPDF = page(.exportPDF, { $0.commandPageSupports(.pdf) }, { $0.commandPage?.exportPDF() })
    static let saveWebArchive = page(
        .saveWebArchive, { $0.commandPageSupports(.webArchive) }, { $0.commandPage?.exportWebArchive() })
    static let printPage = page(.printPage, { $0.commandPageSupports(.print) }, { $0.commandPage?.printPage() })
    static let capturePage = page(
        .capturePage, { $0.commandPage?.canCapture == true },
        isOn: { $0.commandPage?.isRegionCapturePresented == true }, { $0.commandPage?.toggleRegionCapture() })
    static let clearSiteCookies = page(
        .clearSiteCookies, { $0.commandPageShowsSite }, { $0.clearCommandPageSiteData(.siteData) })
    static let clearSiteCache = page(
        .clearSiteCache, { $0.commandPageShowsSite }, { $0.clearCommandPageSiteData(.cache) })
    static let toggleSidebar = cmd(
        .toggleSidebar, { $0.showsSidebar != nil }, title: { $0.sidebarTitle }, { $0.toggleSidebar() })
    static let toggleReaderFocus = cmd(.toggleReaderFocus) { $0.chrome.shellRequest = .toggleReaderFocus }
    static let collapseAllFolders = cmd(.collapseAllFolders, { $0.canCollapseAllFolders }, { $0.collapseAllFolders() })
    static let showHistory = cmd(.showHistory) { $0.chrome.showHistory() }
    static let showArchive = cmd(.showArchive, { _ in false }, offered: false, { _ in })
    static let showDownloads = cmd(
        .showDownloads, { $0.supportsEngineCapability(.downloads) }, isOn: { $0.chrome.isDownloadsPresented },
        { actions in
            guard !(actions.browser.shownSpace.map(actions.spaceAccess.isLocked) ?? false) else {
                actions.chrome.isDownloadsPresented = false
                return
            }
            actions.chrome.isDownloadsPresented.toggle()
        })
    static let showWebInspector = page(
        .showWebInspector, { $0.supportsPageCapability(.inspector) }, { _ = $0.shownPage?.showWebInspector() })
    static let toggleTranslationToolbar = page(
        .toggleTranslationToolbar,
        {
            $0.supportsPageCapability(.translation) && $0.shownPage?.readerModeState.isActive != true
                && $0.shownPage?.translation.isOffered == true
        }, title: { $0.shownPage?.translation.actionTitle }, { $0.shownPage?.translation.act() })
    static let openNextExtension = page(
        .openNextExtension, { $0.canOpenNextExtension }, withoutWindow: .opensNextExtensionOverKeyPopup,
        { $0.openNextExtension() })
    /// Opens Ask in the Companion Ask Drawer (or Space's Ask tab), outside private, locked, or Mini Windows.
    static let toggleAskPanel = cmd(
        .toggleAskPanel,
        { $0.offersAsk && $0.browser.shownTab?.nativeView != .ask && !$0.chrome.isCommandPalettePresented },
        title: { $0.chrome.isAskDrawerPresented ? "Hide Agents" : "Show Agents" },
        clankerTitle: { $0.chrome.isAskDrawerPresented ? "Hide Clankers" : "Show Clankers" },
        { $0.chrome.askDrawerRequest = .toggle })
    static let openAsk = cmd(
        .openAsk, { $0.offersAsk }, clankerTitle: { _ in "Open Clankers" },
        { $0.browser.openAsk() })
    static let askAboutPage = page(
        .askAboutPage, { $0.offersAsk && BrowserAskPageContext(page: $0.commandPage) != nil }, palette: true,
        { $0.chrome.openAsk(attachingPage: true) })
    /// ⌘1–⌘9 and ⌃1–⌃9: selects the stop or Space assigned to the number.
    static let selectNumbered = Self(
        kind: .selectNumbered, isAvailable: { $0.numberedSelections[$1] != nil }, title: { _ in nil },
        isOn: { _ in nil },
        run: { if let selection = $0.numberedSelections[$1] { $0.select(selection) } },
        withoutWindow: nil, actsOnPage: false, managesPalette: false, isOfferedInMenuBar: true)
    static let all = [
        newWindow, newBlankWindow, newQuickWindow, newTab, openLocation, toggleCommandBar, openFile, newPrivateWindow,
        closeTabOrWindow, closeWindow, back, forward, reloadPage, stopLoading, reloadFromOrigin,
        toggleSelectedTabPinned, toggleSelectedTabSaved, returnToSavedAddress, duplicateTab, reopenClosedTab,
        clearOtherTabs, clearAllTabs, archiveTab, previousTab, nextTab, mostRecentTab, mostRecentTabBackward,
        splitWithNextTab, focusNextSplitCard, focusPreviousSplitCard, removeTabFromSplit, separateSplitTabs,
        moveSplitCardLeft, moveSplitCardRight, previousSpace, nextSpace, toggleReaderMode,
        togglePictureInPicture, toggleContentBlocking,
        blockElement, showBlockedElements, findInPage, findNext, findPrevious, zoomIn, zoomOut, actualSize,
        copyPageLink, copyPageLinkAsMarkdown, copyPageTitle, showPageQRCode, openPageInPrivateWindow, sharePage,
        exportPDF, saveWebArchive, printPage, capturePage, clearSiteCookies, clearSiteCache, toggleSidebar,
        toggleReaderFocus, collapseAllFolders, showHistory, showArchive, showDownloads, showWebInspector,
        toggleTranslationToolbar, openNextExtension, toggleAskPanel, openAsk, askAboutPage, selectNumbered,
    ]
    private static let byKind = Dictionary(uniqueKeysWithValues: all.map { ($0.kind, $0) })

    // MARK: - Variables

    let kind: ShortcutCommand.Kinds
    let isAvailable: @MainActor (BrowserCommandActions, ShortcutCommand) -> Bool
    let title: @MainActor (BrowserCommandActions) -> LocalizedStringResource?
    var clankerTitle: (@MainActor (BrowserCommandActions) -> LocalizedStringResource)?
    let isOn: @MainActor (BrowserCommandActions) -> Bool?
    let run: @MainActor (BrowserCommandActions, ShortcutCommand) -> Void
    let withoutWindow: BrowserMacWindowlessCommand?
    let actsOnPage: Bool
    /// When false, any open command palette closes before the command runs.
    let managesPalette: Bool
    /// False hides unimplemented stubs from the menu bar.
    let isOfferedInMenuBar: Bool

    // MARK: - Actions - Lookup

    static func of(_ command: ShortcutCommand) -> BrowserMacCommand? { byKind[command.kind] }
    private static func cmd(
        _ kind: ShortcutCommand.Kinds, _ when: @escaping @MainActor (BrowserCommandActions) -> Bool = { _ in true },
        actsOnPage: Bool = false,
        title: @escaping @MainActor (BrowserCommandActions) -> LocalizedStringResource? = { _ in nil },
        clankerTitle: (@MainActor (BrowserCommandActions) -> LocalizedStringResource)? = nil,
        isOn: @escaping @MainActor (BrowserCommandActions) -> Bool? = { _ in nil },
        withoutWindow: BrowserMacWindowlessCommand? = nil, palette: Bool = false, offered: Bool = true,
        _ run: @escaping @MainActor (BrowserCommandActions) -> Void
    ) -> Self {
        Self(
            kind: kind, isAvailable: { actions, _ in when(actions) }, title: title, clankerTitle: clankerTitle,
            isOn: isOn, run: { actions, _ in run(actions) }, withoutWindow: withoutWindow, actsOnPage: actsOnPage,
            managesPalette: palette, isOfferedInMenuBar: offered)
    }
    private static func page(
        _ kind: ShortcutCommand.Kinds, _ when: @escaping @MainActor (BrowserCommandActions) -> Bool = { _ in true },
        title: @escaping @MainActor (BrowserCommandActions) -> LocalizedStringResource? = { _ in nil },
        isOn: @escaping @MainActor (BrowserCommandActions) -> Bool? = { _ in nil },
        withoutWindow: BrowserMacWindowlessCommand? = nil, palette: Bool = false, offered: Bool = true,
        _ run: @escaping @MainActor (BrowserCommandActions) -> Void
    ) -> Self {
        cmd(
            kind, when, actsOnPage: true, title: title, isOn: isOn, withoutWindow: withoutWindow, palette: palette,
            offered: offered, run)
    }
}

/// Behavior for a command when no browser window is key.
@MainActor
struct BrowserMacWindowlessCommand {
    // MARK: - Static Variables

    static let closesKeyWindow = Self(
        isAvailable: { _ in NSApp.keyWindow?.styleMask.contains(.closable) == true },
        run: { _ in NSApp.keyWindow?.performClose(nil) })
    static let opensNextExtensionOverKeyPopup = Self(
        isAvailable: { $0.keyChildParentPageActions?.canOpenNextExtension == true },
        run: { $0.keyChildParentPageActions?.openNextExtension() })

    // MARK: - Variables

    let isAvailable: @MainActor (BrowserMacWindows) -> Bool
    let run: @MainActor (BrowserMacWindows) -> Void

    // MARK: - Initializers

    static func always(_ run: @escaping @MainActor (BrowserMacWindows) -> Void) -> Self {
        Self(isAvailable: { _ in true }, run: run)
    }
}

extension BrowserCommandActions {
    fileprivate var offersAsk: Bool {
        quickWindowPage == nil && BrowserRootModel.offersAsk(in: browser, access: spaceAccess)
    }

    private var isOnAgents: Bool { offersAsk && browser.shownTab?.nativeView == .ask }

    /// Whether the sidebar the window has now is open, or nil where it has none.
    fileprivate var showsSidebar: Bool? { chrome.showsSidebar(in: .preferred, onAgents: isOnAgents) }

    fileprivate var sidebarTitle: LocalizedStringResource {
        let isShown = showsSidebar == true
        guard isOnAgents, !BrowserTabLayout.preferred.showsSidebar else {
            return isShown ? "Hide Sidebar" : "Show Sidebar"
        }
        return isShown ? "Hide Chat List" : "Show Chat List"
    }
}
