import SwiftUI

/// What one command does on iPhone and iPad from a hardware keyboard: whether
/// it can run now and what it runs. A command this table leaves out has no
/// answer on the platform, such as another kind of window or the Web Inspector.
@MainActor
struct MobileBrowserCommand {
    typealias Context = MobileBrowserCommandContext

    // MARK: - Static Variables

    /// What each of the core's commands does on the platform.
    static let all: [ShortcutCommand: MobileBrowserCommand] = [
        // Tabs
        .newTab: .init(menuTitle: { _ in "New Tab" }, run: { $0.model.openNewTabAndSearch() }),
        .closeTabOrWindow: .init(
            menuTitle: { $0?.showsPeek == true ? "Close Peek" : "Close Tab" },
            isEnabled: { $0.canCloseTab }, run: { $0.closeTab() }),
        .toggleSelectedTabPinned: .init(
            menuTitle: { $0?.browser.shownTab?.placement == .pinned ? "Unpin Tab" : "Pin Tab" },
            isEnabled: { $0.browser.shownTab != nil }, run: { $0.togglePin() }),
        .toggleSelectedTabSaved: .init(
            menuTitle: { $0?.browser.shownTab?.placement == .saved ? "Unsave Tab" : "Save Tab" },
            isEnabled: { $0.browser.shownTab.map { !$0.isStartPage } ?? false }, run: { $0.toggleSaved() }),
        .duplicateTab: .init(
            isEnabled: { $0.browser.allows(.duplicateTab) },
            run: { $0.change { $0.duplicateSelectedTab() != nil } }),
        .reopenClosedTab: .init(
            isEnabled: { $0.browser.allows(.reopenClosedTab) }, run: { $0.change { $0.reopenClosedTab() } }),
        .clearOtherTabs: .init { $0.clearTabs(keepingShownTab: true) },
        .clearAllTabs: .init { $0.clearTabs(keepingShownTab: false) },
        .archiveTab: .init(
            isEnabled: { $0.canArchiveTab }, run: { $0.change { $0.archiveSelectedTab() != nil } }),
        .previousTab: .init(
            isEnabled: { $0.hasOtherTabs }, run: { $0.change { $0.selectAdjacentTab(.previous) != nil } }),
        .nextTab: .init(isEnabled: { $0.hasOtherTabs }, run: { $0.change { $0.selectAdjacentTab(.next) != nil } }),
        .mostRecentTab: .init(
            isEnabled: { $0.canJumpToRecentTab }, run: { $0.change { $0.showMostRecentTab() } }),
        .mostRecentTabBackward: .init(
            isEnabled: { $0.canJumpToRecentTab }, run: { $0.change { $0.showLeastRecentTab() } }),
        .splitWithNextTab: .init(
            isEnabled: { $0.browser.allows(.splitWithNextTab) },
            defaultShortcut: KeyboardShortcut("s", modifiers: [.option, .command]),
            run: { $0.splitWithNextTab() }),
        .focusNextSplitCard: .init(isEnabled: isInSplit, run: { $0.focusSplitCard(offset: 1) }),
        .focusPreviousSplitCard: .init(isEnabled: isInSplit, run: { $0.focusSplitCard(offset: -1) }),
        .removeTabFromSplit: .init(isEnabled: isInSplit, run: { $0.removeTabFromSplit() }),
        .separateSplitTabs: .init(isEnabled: isInSplit, run: { $0.separateSplitTabs() }),
        .moveSplitCardLeft: .init(isEnabled: { $0.canMoveSplitCard(.left) }, run: { $0.moveSplitCard(.left) }),
        .moveSplitCardRight: .init(isEnabled: { $0.canMoveSplitCard(.right) }, run: { $0.moveSplitCard(.right) }),
        // Spaces
        .previousSpace: .init(
            isEnabled: hasOtherSpaces, run: { $0.change { $0.selectAdjacentSpace(.previous) != nil } }),
        .nextSpace: .init(isEnabled: hasOtherSpaces, run: { $0.change { $0.selectAdjacentSpace(.next) != nil } }),
        .newPrivateWindow: .init(
            menuTitle: { $0?.isPrivate == true ? "Leave Private Browsing" : "Private Browsing" },
            run: { $0.togglePrivateBrowsing() }),
        // The page
        .openLocation: .init(menuTitle: { _ in "Open Location" }, run: { $0.model.editAddress() }),
        .back: .init(isEnabled: { $0.page?.live.canGoBack == true }, run: { $0.page?.goBack() }),
        .forward: .init(isEnabled: { $0.page?.live.canGoForward == true }, run: { $0.page?.goForward() }),
        .reloadPage: .init(isEnabled: hasPage, run: { $0.page?.reloadOrStop() }),
        .stopLoading: .init(isEnabled: { $0.page?.live.isLoading == true }, run: { $0.page?.stopLoading() }),
        .reloadFromOrigin: .init(isEnabled: hasPage, run: { $0.page?.performReload(.fromOrigin) }),
        .toggleReaderMode: .init(
            menuTitle: { $0?.page?.readerModeState.actionTitle ?? "Show Reader" },
            isEnabled: { $0.page?.readerModeState.canToggle == true },
            defaultShortcut: KeyboardShortcut("r", modifiers: [.option, .command]),
            run: { $0.page?.toggleReaderMode() }),
        .toggleContentBlocking: .init(
            menuTitle: { context in
                context.map { $0.blockingSwitch?.title ?? "Turn Off Blocking on This Site" } ?? "Content Blocking"
            }, isAvailable: canToggleContentBlocking, isEnabled: canToggleContentBlocking,
            run: { $0.toggleContentBlocking() }),
        .blockElement: .init(
            isEnabled: hasPage, run: { context in Task { await context.page?.pickElementToBlock() } }),
        .showBlockedElements: .init(
            isEnabled: { $0.blockedElements?.exist == true }, run: { $0.showBlockedElements() }),
        .findInPage: .init(isEnabled: hasPage, run: { $0.findOnPage() }),
        .findNext: .init(isEnabled: canFindAgain, run: { $0.page?.find.findAgain(.forward) }),
        .findPrevious: .init(isEnabled: canFindAgain, run: { $0.page?.find.findAgain(.backward) }),
        .zoomIn: .init(isEnabled: hasTabPage, run: { $0.model.pages.zoomIn() }),
        .zoomOut: .init(isEnabled: hasTabPage, run: { $0.model.pages.zoomOut() }),
        .actualSize: .init(isEnabled: hasTabPage, run: { $0.model.pages.resetZoom() }),
        .copyPageLink: .init(isEnabled: hasTabPage, run: { $0.model.pages.copyPageLink() }),
        .copyPageLinkAsMarkdown: .init(isEnabled: hasTabPage, run: { $0.model.pages.copyPageLinkAsMarkdown() }),
        .copyPageTitle: .init(isEnabled: hasTabPage, run: { $0.model.pages.copyPageTitle() }),
        .openPageInPrivateWindow: .init(
            menuTitle: { _ in "Open in Private Browsing" }, isAvailable: { !$0.isPrivate }, isEnabled: hasPage,
            run: { $0.openPageInPrivateBrowsing() }),
        .printPage: .init(isEnabled: hasPage, run: { $0.page?.printPage() }),
        .clearSiteCookies: .init(isEnabled: showsSite, run: { $0.clearSiteData(.siteData) }),
        .clearSiteCache: .init(isEnabled: showsSite, run: { $0.clearSiteData(.cache) }),
        .toggleTranslationToolbar: .init(
            menuTitle: { $0?.translation?.actionTitle }, isAvailable: { $0.translation?.isOffered == true },
            run: { $0.translation?.act() }),
        // The window
        .toggleSidebar: .init(
            menuTitle: { $0?.model.showsSidebar == true ? "Hide Sidebar" : "Show Sidebar" },
            isAvailable: isWide, isEnabled: isWide, run: { $0.toggleSidebar() }),
        .collapseAllFolders: .init(
            isEnabled: { $0.browser.canCollapseShownSpaceFolders(accessController: $0.model.spaceAccess) },
            run: { $0.collapseAllFolders() }),
        .showHistory: .init { $0.model.send(.present(.history)) },
        .showArchive: .init { $0.model.send(.present(.archive)) },
        .showDownloads: .init { $0.model.presentDownloads() },
        // Ask sends what it reads to a paired Mac, so private browsing never
        // offers it.
        .toggleAskPanel: .init(
            isAvailable: { !$0.isPrivate && OhmAIFeatures.shared.isEnabled },
            run: {
                if $0.model.presentation.isAsking {
                    $0.model.send(.close)
                } else {
                    $0.model.startAsking(attachingPage: false)
                }
            }),
        .openAsk: .init(
            isAvailable: { !$0.isPrivate && OhmAIFeatures.shared.isEnabled },
            run: { $0.model.openAskTab() }),
        .askAboutPage: .init(
            isAvailable: { !$0.isPrivate && OhmAIFeatures.shared.isEnabled }, isEnabled: hasTabPage,
            run: { $0.model.startAsking(attachingPage: true) }),
    ]

    private static let hasPage = { @MainActor (context: Context) in context.page != nil }
    private static let hasTabPage = { @MainActor (context: Context) in !context.showsPeek && context.page != nil }
    private static let canToggleContentBlocking = { @MainActor (context: Context) in context.blockingSwitch != nil }
    private static let showsSite = { @MainActor (context: Context) in
        context.page?.live.displayURL?.host()?.isEmpty == false
    }
    private static let canFindAgain = { @MainActor (context: Context) in context.page?.find.canFindAgain == true }
    private static let isInSplit = { @MainActor (context: Context) in context.browser.allows(.separateSplitTabs) }
    private static let hasOtherSpaces = { @MainActor (context: Context) in context.browser.spaceModels.count > 1 }
    private static let isWide = { @MainActor (context: Context) in context.model.isWide }

    // MARK: - Variables

    /// What the menu calls it in a window, when that is not the core's own
    /// title; the menu calls on it with no window as well.
    let menuTitle: @MainActor (Context?) -> LocalizedStringResource?
    /// Whether the menu lists it in a window now.
    let isAvailable: @MainActor (Context) -> Bool
    /// Whether it can run in a window it is available in.
    let isEnabled: @MainActor (Context) -> Bool
    /// Fallback shortcut when the core catalog defines no default for this command.
    let defaultShortcut: KeyboardShortcut?
    let run: @MainActor (Context) -> Void

    // MARK: - Initializers

    private init(
        menuTitle: @escaping @MainActor (Context?) -> LocalizedStringResource? = { _ in nil },
        isAvailable: @escaping @MainActor (Context) -> Bool = { _ in true },
        isEnabled: @escaping @MainActor (Context) -> Bool = { _ in true },
        defaultShortcut: KeyboardShortcut? = nil,
        run: @escaping @MainActor (Context) -> Void
    ) {
        self.menuTitle = menuTitle
        self.isAvailable = isAvailable
        self.isEnabled = isEnabled
        self.defaultShortcut = defaultShortcut
        self.run = run
    }
}
