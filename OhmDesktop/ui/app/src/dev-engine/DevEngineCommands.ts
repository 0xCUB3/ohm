import {
    type AdoptOfferedPage,
    type ApproveEngineDownload,
    BeforeUnloadAnswered,
    type CancelEngineDownload,
    type ChangeEngineExtension,
    type CheckBeforeUnload,
    type ClosePage,
    type CreatePage,
    DataErased,
    type DownloadExtension,
    type DropStagedLink,
    type EndExtensionInstall,
    type EngineCommand,
    type EngineCommandPerformer,
    type EraseBrowsingData,
    type EraseProfileData,
    type EraseSiteData,
    type ExitPictureInPicture,
    ExtensionInstallFailed,
    ExtensionInstallFailure,
    ExtensionsListed,
    type GoToHistoryEntry,
    type GroupPages,
    type InstallExtensionPackage,
    type ListEngineExtensions,
    type LoadPage,
    type MoveEngineExtensionPin,
    PageClosed,
    PageCreated,
    PageCreationFailed,
    type PauseEngineDownload,
    performEngineCommand,
    type ReadSiteCookies,
    type ReadSiteData,
    type RecoverPage,
    type RejectOfferedPage,
    type RemoveEngineDownload,
    type ResumeEngineDownload,
    type SetEngineExtensionSites,
    type SettleAuthentication,
    type SettleDownloadDestination,
    type SettleExtensionInstall,
    type SettlePermission,
    type SettleScriptDialog,
    SiteCookiesRead,
    SiteCookiesWritten,
    SiteDataRead,
    StagedLinkUnavailable,
    type StageNavigation,
    type WriteSiteCookies,
} from "@ohm/contracts";
import type { RegisteredEngine } from "@ohm/core-client";

import type { DevEngine } from "./DevEngine";

/**
 * What the development engine does with each command the core issues it, and
 * what it reports back, as an engine binding must, so nothing the core waits
 * on waits forever. Its frames are sandboxed without pop-ups, dialogs,
 * downloads or permissions, and it installs no extensions and keeps no
 * website data of its own, so most commands meet nothing: an erasure finds
 * nothing left, a reading finds no sites, a page asked whether it may go
 * agrees, and the profile's extensions are none.
 */
export class DevEngineCommands implements EngineCommandPerformer<RegisteredEngine> {
    // #region Variables

    private readonly pages: DevEngine;

    // #endregion

    // #region Constructors

    public constructor(pages: DevEngine) {
        this.pages = pages;
    }

    // #endregion

    // #region Actions - Performing

    /** Does what `command` asks, reporting to `engine`. */
    public perform(command: EngineCommand, engine: RegisteredEngine): void {
        performEngineCommand(command, this, engine);
    }

    // #endregion

    // #region Actions - Pages

    /** The engine offers no pages: its frames may open none. */
    public adoptOfferedPage(command: AdoptOfferedPage, engine: RegisteredEngine): void {
        void engine.report(PageCreationFailed({ pageId: command.pageId }));
    }

    /**
     * A page its owner let go. A frame keeps no history to hand back, so a
     * page the core unloaded comes back by loading its tab's address again.
     */
    public closePage(command: ClosePage, engine: RegisteredEngine): void {
        this.pages.close(command.pageId);
        void engine.report(PageClosed({ pageId: command.pageId, restoreState: null }));
    }

    /** A frame for the page, which loads the address an earlier page of its tab kept, when it kept one. */
    public createPage(command: CreatePage, engine: RegisteredEngine): void {
        const page = this.pages.open(command.pageId);
        void (async (): Promise<void> => {
            await engine.report(PageCreated({ pageId: command.pageId }));
            if (command.restoreState) await this.pages.load(page, command.restoreState.url, engine);
        })();
    }

    /** A frame plays nothing in Picture in Picture. */
    public exitPictureInPicture(_command: ExitPictureInPicture, _engine: RegisteredEngine): void {}

    /** The engine keeps no history entries of a frame's, so going to one starts nothing. */
    public goToHistoryEntry(_command: GoToHistoryEntry, _engine: RegisteredEngine): void {}

    public loadPage(command: LoadPage, engine: RegisteredEngine): void {
        const page = this.pages.pages.get(command.pageId);
        if (page) void this.pages.load(page, command.url, engine);
    }

    /** A frame's renderer never stops on its own, but a page asked to recover loads its address again. */
    public recoverPage(command: RecoverPage, engine: RegisteredEngine): void {
        const page = this.pages.pages.get(command.pageId);
        if (page?.url) void this.pages.load(page, page.url, engine);
    }

    /** No page was offered, so there is nothing to close. */
    public rejectOfferedPage(_command: RejectOfferedPage, _engine: RegisteredEngine): void {}

    // #endregion

    // #region Actions - Tab Groups

    /** Frames keep no tab groups; the binding reports nothing of what it changes. */
    public groupPages(_command: GroupPages, _engine: RegisteredEngine): void {}

    // #endregion

    // #region Actions - Navigation

    /** The engine staged no link, so there is none to forget. */
    public dropStagedLink(_command: DropStagedLink, _engine: RegisteredEngine): void {}

    /** The engine staged no link, so the one named no longer applies. */
    public stageNavigation(command: StageNavigation, engine: RegisteredEngine): void {
        void engine.report(StagedLinkUnavailable({ pageId: command.pageId }));
    }

    // #endregion

    // #region Actions - Prompts

    /** A sandboxed frame may not ask the person to stay, so every page may go. */
    public checkBeforeUnload(command: CheckBeforeUnload, engine: RegisteredEngine): void {
        void engine.report(BeforeUnloadAnswered({ pageId: command.pageId, proceeds: true }));
    }

    /** The engine raises no sign-in requests. */
    public settleAuthentication(_command: SettleAuthentication, _engine: RegisteredEngine): void {}

    /** The engine raises no extension installs. */
    public settleExtensionInstall(_command: SettleExtensionInstall, _engine: RegisteredEngine): void {}

    /** A sandboxed frame may ask for no permission. */
    public settlePermission(_command: SettlePermission, _engine: RegisteredEngine): void {}

    /** A sandboxed frame may open no dialog. */
    public settleScriptDialog(_command: SettleScriptDialog, _engine: RegisteredEngine): void {}

    // #endregion

    // #region Actions - Extensions

    /** The profile's extensions changed, which leaves them none. */
    public changeEngineExtension(command: ChangeEngineExtension, engine: RegisteredEngine): void {
        void engine.report(ExtensionsListed({ profileId: command.profileId, extensions: [] }));
    }

    /** The engine downloads no extension package. */
    public downloadExtension(command: DownloadExtension, engine: RegisteredEngine): void {
        void engine.report(
            ExtensionInstallFailed({
                installId: command.installId,
                profileId: command.profileId,
                reason: ExtensionInstallFailure.downloadFailed,
            }),
        );
    }

    /** No install runs, so there is nothing to end. */
    public endExtensionInstall(_command: EndExtensionInstall, _engine: RegisteredEngine): void {}

    /** The engine installs no extension package. */
    public installExtensionPackage(command: InstallExtensionPackage, engine: RegisteredEngine): void {
        void engine.report(
            ExtensionInstallFailed({
                installId: command.installId,
                profileId: command.profileId,
                reason: ExtensionInstallFailure.refused,
            }),
        );
    }

    /** Every profile has no extensions installed. */
    public listEngineExtensions(command: ListEngineExtensions, engine: RegisteredEngine): void {
        void engine.report(ExtensionsListed({ profileId: command.profileId, extensions: [] }));
    }

    /** The profile pins no extensions, which a move leaves as they were. */
    public moveEngineExtensionPin(command: MoveEngineExtensionPin, engine: RegisteredEngine): void {
        void engine.report(ExtensionsListed({ profileId: command.profileId, extensions: [] }));
    }

    /** The profile has no extension to keep to a site. */
    public setEngineExtensionSites(command: SetEngineExtensionSites, engine: RegisteredEngine): void {
        void engine.report(ExtensionsListed({ profileId: command.profileId, extensions: [] }));
    }

    // #endregion

    // #region Actions - Downloads

    /** A sandboxed frame downloads nothing, so no download is named. */
    public approveEngineDownload(_command: ApproveEngineDownload, _engine: RegisteredEngine): void {}

    public cancelEngineDownload(_command: CancelEngineDownload, _engine: RegisteredEngine): void {}

    public pauseEngineDownload(_command: PauseEngineDownload, _engine: RegisteredEngine): void {}

    public removeEngineDownload(_command: RemoveEngineDownload, _engine: RegisteredEngine): void {}

    public resumeEngineDownload(_command: ResumeEngineDownload, _engine: RegisteredEngine): void {}

    public settleDownloadDestination(_command: SettleDownloadDestination, _engine: RegisteredEngine): void {}

    // #endregion

    // #region Actions - Website Data

    /** The engine keeps nothing of a profile's own, so nothing is left. */
    public eraseBrowsingData(command: EraseBrowsingData, engine: RegisteredEngine): void {
        if (this.pages.websiteDataSnapshot) return this.pages.websiteDataSnapshot.eraseBrowsing(command, engine);
        void engine.report(DataErased({ erasureId: command.erasureId, erased: true }));
    }

    /** The engine keeps nothing of a profile's own, so nothing is left; this is what finishes a Space's deletion. */
    public eraseProfileData(command: EraseProfileData, engine: RegisteredEngine): void {
        void engine.report(DataErased({ erasureId: command.erasureId, erased: true }));
    }

    public eraseSiteData(command: EraseSiteData, engine: RegisteredEngine): void {
        if (this.pages.websiteDataSnapshot) return this.pages.websiteDataSnapshot.eraseSites(command, engine);
        void engine.report(DataErased({ erasureId: command.erasureId, erased: true }));
    }

    /** No site keeps data the engine holds, unless a snapshot session asked it to keep some. */
    public readSiteData(command: ReadSiteData, engine: RegisteredEngine): void {
        if (this.pages.websiteDataSnapshot) return this.pages.websiteDataSnapshot.read(command, engine);
        void engine.report(SiteDataRead({ readingId: command.readingId, sites: [], read: true }));
    }

    /** A frame's cookies are the browser's own, so a page takes none with it from here. */
    public readSiteCookies(command: ReadSiteCookies, engine: RegisteredEngine): void {
        void engine.report(SiteCookiesRead({ readingId: command.readingId, cookies: [] }));
    }

    public writeSiteCookies(command: WriteSiteCookies, engine: RegisteredEngine): void {
        void engine.report(SiteCookiesWritten({ writingId: command.writingId }));
    }

    // #endregion
}
