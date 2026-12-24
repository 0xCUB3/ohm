import type * as Actions from "@ohm/contracts";
import { GuideLabel, messageOfRejection, type PlatformActionPerformer } from "@ohm/contracts";

import type { WindowSidebar } from "../shell/Sidebar/WindowSidebar.svelte";
import type { WindowClipboard } from "../WindowClipboard";
import { WindowNotices } from "../WindowNotices";

/**
 * Performs what the core asks of Getting Started's practice window, as the
 * window's own performer (`WindowActionPerformer`) does for a browser window:
 * the practice window is a sidebar over pretend pages, so its sidebar renames,
 * picks looks, asks before deleting and keeps its selection as the window's
 * does, and a copy or a refusal reaches the clipboard and the notices as in
 * any window. It has no pages, palette, lists, Settings, Peek or other
 * windows of its own, so what the core asks of those does nothing there, and
 * what the core never offers on Windows says so if it ever arrives.
 */
export class PracticeActionPerformer implements PlatformActionPerformer {
    // #region Variables

    private readonly sidebar: WindowSidebar;
    private readonly clipboard: WindowClipboard;

    // #endregion

    // #region Constructors

    public constructor(sidebar: WindowSidebar, clipboard: WindowClipboard) {
        this.sidebar = sidebar;
        this.clipboard = clipboard;
    }

    // #endregion

    // #region Actions - Sidebar

    public addFolderToSidebarSelection(action: Actions.AddFolderToSidebarSelection): void {
        this.sidebar.addFolderToSelection(action.spaceId, action.folderId);
    }

    public addTabToSidebarSelection(action: Actions.AddTabToSidebarSelection): void {
        this.sidebar.addTabToSelection(action.spaceId, action.tabId);
    }

    public beginFolderRename(action: Actions.BeginFolderRename): void {
        this.sidebar.renameFolder(action.spaceId, action.folderId);
    }

    public beginSplitGroupRename(action: Actions.BeginSplitGroupRename): void {
        this.sidebar.renameSplitGroup(action.spaceId, action.groupId);
    }

    public beginTabRename(action: Actions.BeginTabRename): void {
        this.sidebar.renameTab(action.spaceId, action.tabId);
    }

    public clearSidebarSelection(action: Actions.ClearSidebarSelection): void {
        this.sidebar.clearSelection(action.spaceId, action.expectedRevision);
    }

    public confirmClearHistory(action: Actions.ConfirmClearHistory): void {
        this.sidebar.confirmClearHistory(action.spaceId);
    }

    public confirmDeleteFolder(action: Actions.ConfirmDeleteFolder): void {
        this.sidebar.confirmDeleteFolder(action.spaceId, action.folderId);
    }

    public pickFolderColor(action: Actions.PickFolderColor): void {
        this.sidebar.chooseFolderLook(action.spaceId, action.folderId, true);
    }

    public pickFolderIcon(action: Actions.PickFolderIcon): void {
        this.sidebar.chooseFolderLook(action.spaceId, action.folderId, false);
    }

    public pickSplitGroupColor(action: Actions.PickSplitGroupColor): void {
        this.sidebar.chooseSplitLook(action.spaceId, action.groupId, true);
    }

    public pickSplitGroupIcon(action: Actions.PickSplitGroupIcon): void {
        this.sidebar.chooseSplitLook(action.spaceId, action.groupId, false);
    }

    public pickTabIcon(action: Actions.PickTabIcon): void {
        this.sidebar.chooseTabIcon(action.spaceId, action.tabId);
    }

    public reselectSidebarItems(action: Actions.ReselectSidebarItems): void {
        this.sidebar.reselect(action.spaceId, action.tabIds, action.folderIds, action.expectedRevision);
    }

    public selectAllSidebarItems(action: Actions.SelectAllSidebarItems): void {
        this.sidebar.selectAll(action.spaceId);
    }

    // #endregion

    // #region Actions - Clipboard and Notices

    public copyLinkMarkdown(action: Actions.CopyLinkMarkdown): void {
        this.clipboard.copyMarkdown(action.link);
    }

    public copyLinkUrls(action: Actions.CopyLinkUrls): void {
        this.clipboard.copyLinks(action.links);
    }

    public copyPlainText(action: Actions.CopyPlainText): void {
        this.clipboard.copyText(action.text);
    }

    public showRejectionNotice(action: Actions.ShowRejectionNotice): void {
        WindowNotices.shared.postFailure(messageOfRejection(action.rejection) ?? GuideLabel.unexplainedFailure.text);
    }

    // #endregion

    // #region Actions - Parts the Practice Window Lacks

    public applyPageZoom(_action: Actions.ApplyPageZoom): void {}

    public verifySpaceProtection(_action: Actions.VerifySpaceProtection): void {}

    public beginSpaceLockRemoval(_action: Actions.BeginSpaceLockRemoval): void {}

    public beginSpaceRename(_action: Actions.BeginSpaceRename): void {}

    public chooseUtilityFilter(_action: Actions.ChooseUtilityFilter): void {}

    public chooseUtilitySurface(_action: Actions.ChooseUtilitySurface): void {}

    public closeHostWindow(_action: Actions.CloseHostWindow): void {}

    public confirmDeleteSpace(_action: Actions.ConfirmDeleteSpace): void {}

    public confirmDeleteSpaceWithSubSpaces(_action: Actions.ConfirmDeleteSpaceWithSubSpaces): void {}

    public confirmJoinSpaceGroup(_action: Actions.ConfirmJoinSpaceGroup): void {}

    public confirmRemoveExtension(_action: Actions.ConfirmRemoveExtension): void {}

    public confirmSeparateSpace(_action: Actions.ConfirmSeparateSpace): void {}

    public editSpaceOhm(_action: Actions.EditSpaceOhm): void {}

    public findNextInPage(_action: Actions.FindNextInPage): void {}

    public findPreviousInPage(_action: Actions.FindPreviousInPage): void {}

    public openDownloadFile(_action: Actions.OpenDownloadFile): void {}

    public openLinkInPeek(_action: Actions.OpenLinkInPeek): void {}

    public openLocationPalette(_action: Actions.OpenLocationPalette): void {}

    public offerClearUndo(_action: Actions.OfferClearUndo): void {}

    public openNewTabPalette(_action: Actions.OpenNewTabPalette): void {}

    public openNormalWindow(_action: Actions.OpenNormalWindow): void {}

    public openPrivateWindow(_action: Actions.OpenPrivateWindow): void {}

    public openQuickWindow(_action: Actions.OpenQuickWindow): void {}

    public openSpaceAppearance(_action: Actions.OpenSpaceAppearance): void {}

    public openWebLink(_action: Actions.OpenWebLink): void {}

    public performStandardMenuAction(_action: Actions.PerformStandardMenuAction): void {}

    public presentFindInPage(_action: Actions.PresentFindInPage): void {}

    public presentSamplePeek(_action: Actions.PresentSamplePeek): void {}

    public presentSetup(_action: Actions.PresentSetup): void {}

    public promotePeekToSpace(_action: Actions.PromotePeekToSpace): void {}

    public refreshExtensionActions(_action: Actions.RefreshExtensionActions): void {}

    public refreshHostPageIcon(_action: Actions.RefreshHostPageIcon): void {}

    public reloadHostPage(_action: Actions.ReloadHostPage): void {}

    public reloadHostPageFromOrigin(_action: Actions.ReloadHostPageFromOrigin): void {}

    public revealDownloadInFolder(_action: Actions.RevealDownloadInFolder): void {}

    public showArtworkCredits(_action: Actions.ShowArtworkCredits): void {}

    public showWebInspector(_action: Actions.ShowWebInspector): void {}

    public showWebInspectorPanel(_action: Actions.ShowWebInspectorPanel): void {}

    public stopHostPage(_action: Actions.StopHostPage): void {}

    /** Ask runs in the Mac, iPhone and iPad apps. */
    public askAboutPage(_action: Actions.AskAboutPage): void {}

    public openAsk(_action: Actions.OpenAsk): void {}

    public toggleAskPanel(_action: Actions.ToggleAskPanel): void {}

    public toggleSidebar(_action: Actions.ToggleSidebar): void {}

    public toggleUtility(_action: Actions.ToggleUtility): void {}

    public unloadHostTabs(_action: Actions.UnloadHostTabs): void {}

    public exportPageAsPdf(_action: Actions.ExportPageAsPdf): void {}

    public openLocalFile(_action: Actions.OpenLocalFile): void {}

    public printHostPage(_action: Actions.PrintHostPage): void {}

    public savePageAsWebArchive(_action: Actions.SavePageAsWebArchive): void {}

    public showPageQrCode(_action: Actions.ShowPageQrCode): void {}

    public startElementBlocking(_action: Actions.StartElementBlocking): void {}

    // #endregion

    // #region Actions - Never Offered

    public addPageToHomeScreen(action: Actions.AddPageToHomeScreen): void {
        this.neverOffered(action);
    }

    public beginDownloadSaveToFiles(action: Actions.BeginDownloadSaveToFiles): void {
        this.neverOffered(action);
    }

    public beginDownloadShare(_action: Actions.BeginDownloadShare): void {}

    public checkForUpdates(action: Actions.CheckForUpdates): void {
        this.neverOffered(action);
    }

    public closePrivateBrowsing(action: Actions.ClosePrivateBrowsing): void {
        this.neverOffered(action);
    }

    public hideCompactToolbar(action: Actions.HideCompactToolbar): void {
        this.neverOffered(action);
    }

    public openBlankWindow(_action: Actions.OpenBlankWindow): void {}

    public openExtensionSidePanel(action: Actions.OpenExtensionSidePanel): void {
        this.neverOffered(action);
    }

    public openGettingStarted(action: Actions.OpenGettingStarted): void {
        this.neverOffered(action);
    }

    public openNextExtension(action: Actions.OpenNextExtension): void {
        this.neverOffered(action);
    }

    public openSettings(action: Actions.OpenSettings): void {
        this.neverOffered(action);
    }

    public shareHostPage(_action: Actions.ShareHostPage): void {}

    public showAbout(action: Actions.ShowAbout): void {
        this.neverOffered(action);
    }

    public showDownloadPreview(action: Actions.ShowDownloadPreview): void {
        this.neverOffered(action);
    }

    public showPasswords(action: Actions.ShowPasswords): void {
        this.neverOffered(action);
    }

    public stopHostTabSharing(action: Actions.StopHostTabSharing): void {
        this.neverOffered(action);
    }

    public tidyOpenTabs(action: Actions.TidyOpenTabs): void {
        this.neverOffered(action);
    }

    public toggleDeveloperToolbar(_action: Actions.ToggleDeveloperToolbar): void {}

    public selectDeveloperViewport(_action: Actions.SelectDeveloperViewport): void {}

    public copyFullPageCapture(_action: Actions.CopyFullPageCapture): void {}

    public savePortraitCapture(_action: Actions.SavePortraitCapture): void {}

    public togglePageCapture(_action: Actions.TogglePageCapture): void {}

    public toggleReaderMode(action: Actions.ToggleReaderMode): void {
        this.neverOffered(action);
    }

    public toggleTranslationToolbar(action: Actions.ToggleTranslationToolbar): void {
        this.neverOffered(action);
    }

    public translateHostPage(action: Actions.TranslateHostPage): void {
        this.neverOffered(action);
    }

    /** An action the core never offers on Windows, which arriving means a rule changed underneath the window. */
    private neverOffered(action: Actions.PlatformAction): never {
        throw new Error(
            `The core never offers ${action.$kind} on Windows, yet asked the practice window to perform it.`,
        );
    }

    // #endregion
}
