import type * as Actions from "@ohm/contracts";
import { type InspectorPanel, messageOfRejection, type PlatformActionPerformer, RefreshPageIcon } from "@ohm/contracts";

import { Downloads } from "../Downloads.svelte";
import { DeveloperTools } from "../shell/DeveloperTools/DeveloperTools";
import { HostWindow } from "../shell/HostWindow";
import { PageDocuments } from "../shell/PageDocuments";
import { WindowClipboard } from "../WindowClipboard";
import { WindowNotices } from "../WindowNotices";
import type { QuickWindowModel } from "./QuickWindowModel.svelte";

/**
 * Performs what the core asks of a Quick Window (`PlatformAction`), as a
 * browser window's `WindowActionPerformer` does: the commands the window runs
 * for its own page, under the identity the shell gives it, come back here.
 * It opens windows, edits its address, keeps its page in a Space, reloads,
 * zooms, inspects, prints and saves its page, copies, and tells of refusals.
 * It has no sidebar, lists, Peek, Settings, Site Controls, application
 * menu or tabs of its own, so what the core asks of those does nothing there, and what the core
 * never offers on Windows says so if it ever arrives.
 */
export class QuickWindowActionPerformer implements PlatformActionPerformer {
    // #region Static Variables

    /** What the person is told of a refused action whose rule says nothing of its own. */
    private static readonly unexplained = "Ohm couldn’t complete that. Try again.";

    // #endregion

    // #region Variables

    private readonly window: QuickWindowModel;
    private readonly clipboard: WindowClipboard;
    private readonly documents: PageDocuments;

    // #endregion

    // #region Constructors

    public constructor(window: QuickWindowModel) {
        this.window = window;
        this.clipboard = new WindowClipboard(window.shell);
        this.documents = new PageDocuments(window.session);
    }

    // #endregion

    // #region Actions - Windows

    public closeHostWindow(_action: Actions.CloseHostWindow): void {
        this.window.requestClose();
    }

    /** Open Location edits the window's address, as the Mac's `openLocationInKeyQuickWindow`. */
    public openLocationPalette(_action: Actions.OpenLocationPalette): void {
        this.window.palette.toggle();
    }

    public openNormalWindow(_action: Actions.OpenNormalWindow): void {
        void this.window.shell.window("new");
    }

    public openPrivateWindow(action: Actions.OpenPrivateWindow): void {
        void this.window.shell.openPrivateWindow(action.initialUrl);
    }

    /** Another Quick Window beside this one, as the Mac's `openQuickWindowBesideKeyQuickWindow`. */
    public openQuickWindow(action: Actions.OpenQuickWindow): void {
        this.window.openBeside(action.spaceId);
    }

    /** Open In's Spaces are the Peek's, as the Mac's Quick Window shares its `BrowserPeekDestinationControl`. */
    public promotePeekToSpace(action: Actions.PromotePeekToSpace): void {
        void this.window.keep(action.spaceId);
    }

    // #endregion

    // #region Actions - Page

    public applyPageZoom(action: Actions.ApplyPageZoom): void {
        this.window.zoom.apply(action.pageId, action.factor, action.percent);
    }

    public refreshHostPageIcon(action: Actions.RefreshHostPageIcon): void {
        void this.window.session.core.request(RefreshPageIcon({ pageId: action.pageId })).catch(() => undefined);
    }

    public reloadHostPage(action: Actions.ReloadHostPage): void {
        void this.window.browsing.reload(action.pageId);
    }

    public reloadHostPageFromOrigin(action: Actions.ReloadHostPageFromOrigin): void {
        void this.window.browsing.reload(action.pageId, true);
    }

    public showWebInspector(action: Actions.ShowWebInspector): void {
        this.inspect(action.pageId, null);
    }

    public showWebInspectorPanel(action: Actions.ShowWebInspectorPanel): void {
        this.inspect(action.pageId, action.panel);
    }

    public stopHostPage(action: Actions.StopHostPage): void {
        void this.window.browsing.stop(action.pageId);
    }

    /** Saves the window's page as a PDF, as the Mac's Quick Window does with the page in front. */
    public exportPageAsPdf(action: Actions.ExportPageAsPdf): void {
        this.documents.exportAsPdf(action.pageId);
    }

    public savePageAsWebArchive(action: Actions.SavePageAsWebArchive): void {
        this.documents.saveAsWebArchive(action.pageId);
    }

    public printHostPage(action: Actions.PrintHostPage): void {
        this.documents.print(action.pageId);
    }

    private inspect(pageId: string, panel: InspectorPanel | null): void {
        DeveloperTools.of(this.window.session).inspect(pageId, panel);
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
        WindowNotices.shared.postFailure(
            messageOfRejection(action.rejection) ?? QuickWindowActionPerformer.unexplained,
        );
    }

    // #endregion

    // #region Actions - Parts a Quick Window Lacks

    public addFolderToSidebarSelection(_action: Actions.AddFolderToSidebarSelection): void {}

    public addTabToSidebarSelection(_action: Actions.AddTabToSidebarSelection): void {}

    public beginFolderRename(_action: Actions.BeginFolderRename): void {}

    public beginSpaceLockRemoval(_action: Actions.BeginSpaceLockRemoval): void {}

    public beginSpaceRename(_action: Actions.BeginSpaceRename): void {}

    public beginSplitGroupRename(_action: Actions.BeginSplitGroupRename): void {}

    public beginTabRename(_action: Actions.BeginTabRename): void {}

    public chooseUtilityFilter(_action: Actions.ChooseUtilityFilter): void {}

    public chooseUtilitySurface(_action: Actions.ChooseUtilitySurface): void {}

    public clearSidebarSelection(_action: Actions.ClearSidebarSelection): void {}

    public confirmClearHistory(_action: Actions.ConfirmClearHistory): void {}

    public confirmDeleteFolder(_action: Actions.ConfirmDeleteFolder): void {}

    public confirmDeleteSpace(_action: Actions.ConfirmDeleteSpace): void {}

    public confirmDeleteSpaceWithSubSpaces(_action: Actions.ConfirmDeleteSpaceWithSubSpaces): void {}

    public confirmJoinSpaceGroup(_action: Actions.ConfirmJoinSpaceGroup): void {}

    public confirmRemoveExtension(_action: Actions.ConfirmRemoveExtension): void {}

    public confirmSeparateSpace(_action: Actions.ConfirmSeparateSpace): void {}

    public editSpaceOhm(_action: Actions.EditSpaceOhm): void {}

    public findNextInPage(_action: Actions.FindNextInPage): void {}

    public findPreviousInPage(_action: Actions.FindPreviousInPage): void {}

    public offerClearUndo(_action: Actions.OfferClearUndo): void {}

    public openDownloadFile(_action: Actions.OpenDownloadFile): void {}

    public openLinkInPeek(_action: Actions.OpenLinkInPeek): void {}

    public openLocalFile(_action: Actions.OpenLocalFile): void {}

    public openNewTabPalette(_action: Actions.OpenNewTabPalette): void {}

    public openSpaceAppearance(_action: Actions.OpenSpaceAppearance): void {}

    public openWebLink(_action: Actions.OpenWebLink): void {}

    public performStandardMenuAction(_action: Actions.PerformStandardMenuAction): void {}

    public pickFolderColor(_action: Actions.PickFolderColor): void {}

    public pickFolderIcon(_action: Actions.PickFolderIcon): void {}

    public pickSplitGroupColor(_action: Actions.PickSplitGroupColor): void {}

    public pickSplitGroupIcon(_action: Actions.PickSplitGroupIcon): void {}

    public pickTabIcon(_action: Actions.PickTabIcon): void {}

    public presentFindInPage(_action: Actions.PresentFindInPage): void {}

    public presentSamplePeek(_action: Actions.PresentSamplePeek): void {}

    public presentSetup(_action: Actions.PresentSetup): void {}

    public refreshExtensionActions(_action: Actions.RefreshExtensionActions): void {}

    public reselectSidebarItems(_action: Actions.ReselectSidebarItems): void {}

    public revealDownloadInFolder(_action: Actions.RevealDownloadInFolder): void {}

    public selectAllSidebarItems(_action: Actions.SelectAllSidebarItems): void {}

    public showArtworkCredits(_action: Actions.ShowArtworkCredits): void {}

    public showPageQrCode(_action: Actions.ShowPageQrCode): void {}

    public startElementBlocking(_action: Actions.StartElementBlocking): void {}

    /** Ask runs in the Mac, iPhone and iPad apps. */
    public askAboutPage(_action: Actions.AskAboutPage): void {}

    public openAsk(_action: Actions.OpenAsk): void {}

    public toggleAskPanel(_action: Actions.ToggleAskPanel): void {}

    public toggleSidebar(_action: Actions.ToggleSidebar): void {}

    public toggleUtility(_action: Actions.ToggleUtility): void {}

    public unloadHostTabs(_action: Actions.UnloadHostTabs): void {}

    public verifySpaceProtection(_action: Actions.VerifySpaceProtection): void {}

    // #endregion

    // #region Actions - Never Offered

    public addPageToHomeScreen(action: Actions.AddPageToHomeScreen): void {
        this.neverOffered(action);
    }

    public beginDownloadSaveToFiles(action: Actions.BeginDownloadSaveToFiles): void {
        this.neverOffered(action);
    }

    public beginDownloadShare(action: Actions.BeginDownloadShare): void {
        new Downloads(this.window.session).shareFile(action.downloadId);
    }

    public checkForUpdates(action: Actions.CheckForUpdates): void {
        this.neverOffered(action);
    }

    public closePrivateBrowsing(action: Actions.ClosePrivateBrowsing): void {
        this.neverOffered(action);
    }

    public hideCompactToolbar(action: Actions.HideCompactToolbar): void {
        this.neverOffered(action);
    }

    public openBlankWindow(action: Actions.OpenBlankWindow): void {
        new HostWindow(this.window.session).openBlank(action.spaceId);
    }

    public openExtensionSidePanel(action: Actions.OpenExtensionSidePanel): void {
        this.neverOffered(action);
    }

    public openGettingStarted(action: Actions.OpenGettingStarted): void {
        this.neverOffered(action);
    }

    public openNextExtension(_action: Actions.OpenNextExtension): void {
        this.window.extensionPopups.openNext();
    }

    public openSettings(action: Actions.OpenSettings): void {
        this.neverOffered(action);
    }

    public shareHostPage(action: Actions.ShareHostPage): void {
        this.documents.share(action.pageId, action.link);
    }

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

    public toggleDeveloperToolbar(action: Actions.ToggleDeveloperToolbar): void {
        DeveloperTools.of(this.window.session).toggle(action.pageId);
    }

    public selectDeveloperViewport(action: Actions.SelectDeveloperViewport): void {
        DeveloperTools.of(this.window.session).selectViewport(action);
    }

    public copyFullPageCapture(action: Actions.CopyFullPageCapture): void {
        void DeveloperTools.of(this.window.session).copyFullPage(action.pageId);
    }

    public savePortraitCapture(action: Actions.SavePortraitCapture): void {
        void DeveloperTools.of(this.window.session).savePortrait(action);
    }

    public togglePageCapture(action: Actions.TogglePageCapture): void {
        DeveloperTools.of(this.window.session).toggleCapture(action.pageId);
    }

    public toggleReaderMode(action: Actions.ToggleReaderMode): void {
        this.window.reader.toggle(action.pageId);
    }

    public toggleTranslationToolbar(action: Actions.ToggleTranslationToolbar): void {
        this.neverOffered(action);
    }

    public translateHostPage(action: Actions.TranslateHostPage): void {
        this.neverOffered(action);
    }

    /** An action the core never offers on Windows, which arriving means a rule changed underneath the window. */
    private neverOffered(action: Actions.PlatformAction): never {
        throw new Error(`The core never offers ${action.$kind} on Windows, yet asked a Quick Window to perform it.`);
    }

    // #endregion
}
