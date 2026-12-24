import type * as Actions from "@ohm/contracts";
import { messageOfRejection, type PlatformActionPerformer, SettingsDestination } from "@ohm/contracts";

import type { Downloads } from "../Downloads.svelte";
import type { ExtensionStore } from "../ExtensionStore";
import type { LocalDocuments } from "../LocalDocuments";
import type { WindowPalette } from "../palette/WindowPalette.svelte";
import type { Session } from "../Session";
import type { WindowSettings } from "../settings/WindowSettings";
import type { SetupLauncher } from "../setup/SetupLauncher.svelte";
import { SpaceAccess } from "../spaces/SpaceAccess";
import type { SpaceQuestions } from "../spaces/SpaceQuestions.svelte";
import { SoftwareUpdates } from "../updates/SoftwareUpdates.svelte";
import type { UtilityPresentation } from "../utilities/UtilityPresentation.svelte";
import type { WindowClipboard } from "../WindowClipboard";
import { WindowNotices } from "../WindowNotices";
import type { ClearUndo } from "./ClearUndo";
import { DeveloperTools } from "./DeveloperTools/DeveloperTools";
import { DocumentFocus } from "./DocumentFocus";
import type { PageCosmetics } from "./ElementBlocking/PageCosmetics.svelte";
import type { WindowExtensionPanels } from "./ExtensionActions/WindowExtensionPanels.svelte";
import type { WindowExtensionPopups } from "./ExtensionActions/WindowExtensionPopups.svelte";
import type { HostPages } from "./HostPages";
import type { HostWindow } from "./HostWindow";
import type { PageDocuments } from "./PageDocuments";
import type { PageZoom } from "./PageZoom.svelte";
import type { WindowReaderMode } from "./ReaderMode/WindowReaderMode.svelte";
import type { WindowSidebar } from "./Sidebar/WindowSidebar.svelte";
import { AcceptedSiteAction } from "./SiteControl/AcceptedSiteAction";
import type { SiteControlsRequests } from "./SiteControl/SiteControlsRequests.svelte";
import { StandardMenuWork } from "./StandardMenuWork";
import type { WindowContents } from "./WindowContents.svelte";
import type { WindowEditing } from "./WindowEditing";
import type { WindowGuide } from "./WindowGuide";
import type { WindowPeek } from "./WindowPeek.svelte";

// #region Types

/** The parts of a window that perform what the core asks of it. */
export interface WindowParts {
    readonly window: HostWindow;
    readonly contents: WindowContents;
    readonly pages: HostPages;
    readonly documents: PageDocuments;
    readonly zoom: PageZoom;
    readonly sidebar: WindowSidebar;
    readonly palette: WindowPalette;
    readonly utilities: UtilityPresentation;
    readonly settings: WindowSettings;
    readonly setup: SetupLauncher;
    readonly spaces: SpaceQuestions;
    readonly peek: WindowPeek;
    readonly downloads: Downloads;
    readonly extensions: ExtensionStore;
    readonly extensionPanels: WindowExtensionPanels;
    readonly extensionPopups: WindowExtensionPopups;
    readonly clipboard: WindowClipboard;
    readonly clearUndo: ClearUndo;
    readonly files: LocalDocuments;
    readonly siteControls: SiteControlsRequests;
    readonly cosmetics: PageCosmetics;
    readonly reader: WindowReaderMode;
    readonly editing: WindowEditing;
    readonly guide: WindowGuide;
}

// #endregion

/**
 * Performs what the core asks of a desktop window (`PlatformAction`), as the
 * Mac's `BrowserCommandActions` performs it: each action goes to the part of
 * the window that does the work. An action the core never offers on Windows
 * says so if it ever arrives.
 */
export class WindowActionPerformer implements PlatformActionPerformer {
    // #region Static Variables

    /** What the person is told of a refused action whose rule says nothing of its own. */
    private static readonly unexplained = "Ohm couldn’t complete that. Try again.";

    // #endregion

    // #region Variables

    private readonly parts: WindowParts;
    private readonly session: Session;

    // #endregion

    // #region Constructors

    public constructor(session: Session, parts: WindowParts) {
        this.parts = parts;
        this.session = session;
        $effect(() => session.core.state.platformActions.attach(session.windowId, this, new DocumentFocus()));
    }

    // #endregion

    // #region Actions - Windows and Chrome

    public openNormalWindow(_action: Actions.OpenNormalWindow): void {
        this.parts.window.openNew();
    }

    public openBlankWindow(action: Actions.OpenBlankWindow): void {
        this.parts.window.openBlank(action.spaceId);
    }

    /** A Quick Window over this window, in the Space the core names or the one the window shows. */
    public openQuickWindow(action: Actions.OpenQuickWindow): void {
        const spaceId = action.spaceId ?? this.parts.contents.space?.id;
        if (spaceId) void this.parts.window.openQuick(spaceId, action.initialUrl);
    }

    public openPrivateWindow(action: Actions.OpenPrivateWindow): void {
        this.parts.window.openPrivate(action.initialUrl);
    }

    public closeHostWindow(_action: Actions.CloseHostWindow): void {
        this.parts.window.requestClose();
    }

    public openNewTabPalette(_action: Actions.OpenNewTabPalette): void {
        this.parts.palette.toggleNewTab();
    }

    public openLocationPalette(action: Actions.OpenLocationPalette): void {
        this.parts.palette.toggleLocation(action.initialAddress);
    }

    /** Ask runs in the Mac, iPhone and iPad apps. */
    public askAboutPage(_action: Actions.AskAboutPage): void {}

    public openAsk(_action: Actions.OpenAsk): void {}

    public toggleAskPanel(_action: Actions.ToggleAskPanel): void {}

    public toggleSidebar(_action: Actions.ToggleSidebar): void {
        this.parts.sidebar.togglePresentation();
    }

    public toggleUtility(action: Actions.ToggleUtility): void {
        this.parts.utilities.toggle(action.surface);
    }

    public chooseUtilitySurface(action: Actions.ChooseUtilitySurface): void {
        this.parts.utilities.choose(action.spaceId, action.surface);
    }

    public chooseUtilityFilter(action: Actions.ChooseUtilityFilter): void {
        this.parts.utilities.chooseFilter(action.surface, action.filter);
    }

    public openSettings(_action: Actions.OpenSettings): void {
        this.parts.settings.open();
    }

    public openSpaceAppearance(action: Actions.OpenSpaceAppearance): void {
        this.parts.settings.openSpaceAppearance(action.spaceId);
    }

    public openLocalFile(_action: Actions.OpenLocalFile): void {
        void this.parts.files.choose().catch(() => WindowNotices.shared.postFailure(WindowActionPerformer.unexplained));
    }

    /** A row of the standard menus the window's application menu holds, as AppKit performs the Mac's. */
    public performStandardMenuAction(action: Actions.PerformStandardMenuAction): void {
        StandardMenuWork.of(action.action)?.perform({ editing: this.parts.editing, window: this.parts.window });
    }

    // #endregion

    // #region Actions - App and Space Services

    public showPasswords(action: Actions.ShowPasswords): void {
        this.parts.settings.openPasswords(action.spaceId);
    }

    public closePrivateBrowsing(action: Actions.ClosePrivateBrowsing): void {
        this.neverOffered(action);
    }

    public tidyOpenTabs(action: Actions.TidyOpenTabs): void {
        this.neverOffered(action);
    }

    public showArtworkCredits(_action: Actions.ShowArtworkCredits): void {
        this.parts.spaces.showCredits();
    }

    /** Windows shows Ohm's version, its updates and where to get help on the About page of Settings. */
    public showAbout(_action: Actions.ShowAbout): void {
        this.parts.settings.openPage(SettingsDestination.about);
    }

    /** Checks for an update where About shows how the check goes, as the Mac's updater shows its own. */
    public checkForUpdates(_action: Actions.CheckForUpdates): void {
        this.parts.settings.openPage(SettingsDestination.about);
        void SoftwareUpdates.shared.check();
    }

    public openGettingStarted(_action: Actions.OpenGettingStarted): void {
        this.parts.guide.open();
    }

    // #endregion

    // #region Actions - Clipboard and Notices

    public copyLinkUrls(action: Actions.CopyLinkUrls): void {
        this.parts.clipboard.copyLinks(action.links);
    }

    public copyLinkMarkdown(action: Actions.CopyLinkMarkdown): void {
        this.parts.clipboard.copyMarkdown(action.link);
    }

    public copyPlainText(action: Actions.CopyPlainText): void {
        this.parts.clipboard.copyText(action.text);
    }

    public showRejectionNotice(action: Actions.ShowRejectionNotice): void {
        WindowNotices.shared.postFailure(messageOfRejection(action.rejection) ?? WindowActionPerformer.unexplained);
    }

    public offerClearUndo(action: Actions.OfferClearUndo): void {
        this.parts.clearUndo.offer(action.spaceId, action.clearId);
    }

    // #endregion

    // #region Actions - Page and Engine

    public reloadHostPage(action: Actions.ReloadHostPage): void {
        this.parts.pages.reload(action.pageId, false);
    }

    public reloadHostPageFromOrigin(action: Actions.ReloadHostPageFromOrigin): void {
        this.parts.pages.reload(action.pageId, true);
    }

    public stopHostPage(action: Actions.StopHostPage): void {
        this.parts.pages.stop(action.pageId);
    }

    public presentFindInPage(action: Actions.PresentFindInPage): void {
        if (!this.parts.utilities.focusSearch() && action.pageId) this.parts.pages.presentFind(action.pageId);
    }

    public findNextInPage(action: Actions.FindNextInPage): void {
        if (action.pageId) this.parts.pages.findAgain(action.pageId, false);
    }

    public findPreviousInPage(action: Actions.FindPreviousInPage): void {
        if (action.pageId) this.parts.pages.findAgain(action.pageId, true);
    }

    public applyPageZoom(action: Actions.ApplyPageZoom): void {
        this.parts.zoom.apply(action.pageId, action.factor, action.percent);
    }

    public toggleReaderMode(action: Actions.ToggleReaderMode): void {
        this.parts.reader.toggle(action.pageId);
    }

    public startElementBlocking(action: Actions.StartElementBlocking): void {
        this.parts.cosmetics.pick(action.pageId, action.fromContextMenu);
    }

    public showWebInspector(action: Actions.ShowWebInspector): void {
        this.parts.pages.inspect(action.pageId, null);
    }

    public showWebInspectorPanel(action: Actions.ShowWebInspectorPanel): void {
        this.parts.pages.inspect(action.pageId, action.panel);
    }

    public toggleDeveloperToolbar(action: Actions.ToggleDeveloperToolbar): void {
        DeveloperTools.of(this.session).toggle(action.pageId);
    }

    public selectDeveloperViewport(action: Actions.SelectDeveloperViewport): void {
        DeveloperTools.of(this.session).selectViewport(action);
    }

    public toggleTranslationToolbar(action: Actions.ToggleTranslationToolbar): void {
        this.neverOffered(action);
    }

    public translateHostPage(action: Actions.TranslateHostPage): void {
        this.neverOffered(action);
    }

    public shareHostPage(action: Actions.ShareHostPage): void {
        this.parts.documents.share(action.pageId, action.link);
    }

    public exportPageAsPdf(action: Actions.ExportPageAsPdf): void {
        this.parts.documents.exportAsPdf(action.pageId);
    }

    public savePageAsWebArchive(action: Actions.SavePageAsWebArchive): void {
        this.parts.documents.saveAsWebArchive(action.pageId);
    }

    public printHostPage(action: Actions.PrintHostPage): void {
        this.parts.documents.print(action.pageId);
    }

    public copyFullPageCapture(action: Actions.CopyFullPageCapture): void {
        void DeveloperTools.of(this.session).copyFullPage(action.pageId);
    }

    public savePortraitCapture(action: Actions.SavePortraitCapture): void {
        void DeveloperTools.of(this.session).savePortrait(action);
    }

    public togglePageCapture(action: Actions.TogglePageCapture): void {
        DeveloperTools.of(this.session).toggleCapture(action.pageId);
    }

    public showPageQrCode(action: Actions.ShowPageQrCode): void {
        const page = this.session.core.state.pages.get(action.pageId);
        const target = page && AcceptedSiteAction.targetFor(page);
        if (target) this.parts.siteControls.showQrCode(target, action.link);
    }

    public addPageToHomeScreen(action: Actions.AddPageToHomeScreen): void {
        this.neverOffered(action);
    }

    public hideCompactToolbar(action: Actions.HideCompactToolbar): void {
        this.neverOffered(action);
    }

    public openNextExtension(_action: Actions.OpenNextExtension): void {
        this.parts.extensionPopups.openNext();
    }

    public refreshHostPageIcon(action: Actions.RefreshHostPageIcon): void {
        this.parts.pages.refreshIcon(action.pageId);
    }

    public stopHostTabSharing(action: Actions.StopHostTabSharing): void {
        this.parts.pages.stopSharing(action.tabId);
    }

    public unloadHostTabs(action: Actions.UnloadHostTabs): void {
        this.parts.pages.unload(action.tabIds);
    }

    // #endregion

    // #region Actions - Inline Renaming

    public beginTabRename(action: Actions.BeginTabRename): void {
        this.parts.sidebar.renameTab(action.spaceId, action.tabId);
    }

    public beginFolderRename(action: Actions.BeginFolderRename): void {
        this.parts.sidebar.renameFolder(action.spaceId, action.folderId);
    }

    public beginSplitGroupRename(action: Actions.BeginSplitGroupRename): void {
        this.parts.sidebar.renameSplitGroup(action.spaceId, action.groupId);
    }

    /** Windows names a Space on its own page of Settings, which opens with its name ready to edit. */
    public beginSpaceRename(action: Actions.BeginSpaceRename): void {
        this.parts.settings.renameSpace(action.spaceId);
    }

    // #endregion

    // #region Actions - Pickers

    public pickTabIcon(action: Actions.PickTabIcon): void {
        this.parts.sidebar.chooseTabIcon(action.spaceId, action.tabId);
    }

    public pickFolderIcon(action: Actions.PickFolderIcon): void {
        this.parts.sidebar.chooseFolderLook(action.spaceId, action.folderId, false);
    }

    public pickFolderColor(action: Actions.PickFolderColor): void {
        this.parts.sidebar.chooseFolderLook(action.spaceId, action.folderId, true);
    }

    public pickSplitGroupIcon(action: Actions.PickSplitGroupIcon): void {
        this.parts.sidebar.chooseSplitLook(action.spaceId, action.groupId, false);
    }

    public pickSplitGroupColor(action: Actions.PickSplitGroupColor): void {
        this.parts.sidebar.chooseSplitLook(action.spaceId, action.groupId, true);
    }

    public editSpaceOhm(action: Actions.EditSpaceOhm): void {
        this.parts.settings.openSpaceAppearance(action.spaceId);
    }

    // #endregion

    // #region Actions - Confirmations

    public confirmDeleteFolder(action: Actions.ConfirmDeleteFolder): void {
        this.parts.sidebar.confirmDeleteFolder(action.spaceId, action.folderId);
    }

    public confirmClearHistory(action: Actions.ConfirmClearHistory): void {
        this.parts.sidebar.confirmClearHistory(action.spaceId);
    }

    public confirmSeparateSpace(action: Actions.ConfirmSeparateSpace): void {
        this.parts.spaces.confirmSeparation(action);
    }

    public confirmJoinSpaceGroup(action: Actions.ConfirmJoinSpaceGroup): void {
        this.parts.spaces.confirmJoin(action);
    }

    public confirmDeleteSpace(action: Actions.ConfirmDeleteSpace): void {
        this.parts.spaces.confirmDeletion(action);
    }

    public confirmDeleteSpaceWithSubSpaces(action: Actions.ConfirmDeleteSpaceWithSubSpaces): void {
        this.parts.spaces.confirmGroupDeletion(action);
    }

    /** Verifies the device owner before the Space receives its protection. */
    public verifySpaceProtection(action: Actions.VerifySpaceProtection): void {
        void SpaceAccess.shared.protectSpace(this.session, action);
    }

    public beginSpaceLockRemoval(action: Actions.BeginSpaceLockRemoval): void {
        this.parts.spaces.removeLock(action);
    }

    // #endregion

    // #region Actions - Sidebar Selection

    public selectAllSidebarItems(action: Actions.SelectAllSidebarItems): void {
        this.parts.sidebar.selectAll(action.spaceId);
    }

    public clearSidebarSelection(action: Actions.ClearSidebarSelection): void {
        this.parts.sidebar.clearSelection(action.spaceId, action.expectedRevision);
    }

    public addTabToSidebarSelection(action: Actions.AddTabToSidebarSelection): void {
        this.parts.sidebar.addTabToSelection(action.spaceId, action.tabId);
    }

    public addFolderToSidebarSelection(action: Actions.AddFolderToSidebarSelection): void {
        this.parts.sidebar.addFolderToSelection(action.spaceId, action.folderId);
    }

    public reselectSidebarItems(action: Actions.ReselectSidebarItems): void {
        this.parts.sidebar.reselect(action.spaceId, action.tabIds, action.folderIds, action.expectedRevision);
    }

    // #endregion

    // #region Actions - Downloads, Peek and Extensions

    public openDownloadFile(action: Actions.OpenDownloadFile): void {
        this.parts.downloads.openFile(action.downloadId);
    }

    public revealDownloadInFolder(action: Actions.RevealDownloadInFolder): void {
        this.parts.downloads.revealFile(action.downloadId);
    }

    public showDownloadPreview(action: Actions.ShowDownloadPreview): void {
        this.neverOffered(action);
    }

    public beginDownloadShare(action: Actions.BeginDownloadShare): void {
        this.parts.downloads.shareFile(action.downloadId);
    }

    public beginDownloadSaveToFiles(action: Actions.BeginDownloadSaveToFiles): void {
        this.neverOffered(action);
    }

    public promotePeekToSpace(action: Actions.PromotePeekToSpace): void {
        void this.parts.peek.promote(action.spaceId);
    }

    public openLinkInPeek(action: Actions.OpenLinkInPeek): void {
        this.parts.peek.openLink(action.pageId, action.url);
    }

    public confirmRemoveExtension(action: Actions.ConfirmRemoveExtension): void {
        this.parts.extensions.askRemoval(this.session, action.spaceId, action.extensionId);
    }

    public refreshExtensionActions(_action: Actions.RefreshExtensionActions): void {
        this.parts.extensions.changedHere();
    }

    public openExtensionSidePanel(action: Actions.OpenExtensionSidePanel): void {
        this.parts.extensionPanels.open(action);
    }

    // #endregion

    // #region Actions - Settings

    public presentSamplePeek(_action: Actions.PresentSamplePeek): void {
        this.parts.peek.presentSample();
    }

    public openWebLink(action: Actions.OpenWebLink): void {
        this.parts.pages.openLink(action.url);
    }

    public presentSetup(action: Actions.PresentSetup): void {
        if (this.session.readyCatalogs) {
            this.parts.setup.open(action.entry);
            return;
        }
        void this.session.catalogs.then(
            () => this.parts.setup.open(action.entry),
            () => undefined,
        );
    }

    // #endregion

    // #region Actions - Unavailable

    /** An action the core never offers on Windows, which arriving means a rule changed underneath the window. */
    private neverOffered(action: Actions.PlatformAction): never {
        throw new Error(`The core never offers ${action.$kind} on Windows, yet asked this window to perform it.`);
    }

    // #endregion
}
