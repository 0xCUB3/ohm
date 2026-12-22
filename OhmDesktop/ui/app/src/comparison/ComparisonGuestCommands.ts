import {
    type ClosePage,
    type CreatePage,
    type EngineCommand,
    type EngineCommandPerformer,
    type EraseProfileData,
    type LoadPage,
    performEngineCommand,
} from "@ohm/contracts";
import type { RegisteredEngine } from "@ohm/core-client";

import type { ComparisonGuests } from "./ComparisonGuests";

/**
 * What the isolated Mac comparison host does with each command the core
 * issues its engine: it makes, loads and closes a guest for a page, and
 * erases a profile's data; it carries nothing else, so every other command
 * meets nothing.
 */
export class ComparisonGuestCommands implements EngineCommandPerformer<RegisteredEngine> {
    // #region Variables

    private readonly guests: ComparisonGuests;

    // #endregion

    // #region Constructors

    public constructor(guests: ComparisonGuests) {
        this.guests = guests;
    }

    // #endregion

    // #region Actions - Performing

    /** Does what `command` asks, reporting to `engine`. */
    public perform(command: EngineCommand, engine: RegisteredEngine): void {
        performEngineCommand(command, this, engine);
    }

    // #endregion

    // #region Actions - Pages

    /** A guest for the page, in the page's profile. */
    public createPage(command: CreatePage, engine: RegisteredEngine): void {
        this.guests.adopt(command.pageId, engine);
        this.guests.send("create", command.pageId, command.profileId);
    }

    public loadPage(command: LoadPage, _engine: RegisteredEngine): void {
        this.guests.send("load", command.pageId, command.url);
    }

    /** The host closes the page's guest, and the page is reported closed at once. */
    public closePage(command: ClosePage, engine: RegisteredEngine): void {
        this.guests.send("close", command.pageId);
        this.guests.closed(command.pageId, engine);
    }

    /** The host erases the profile's data and says when it has. */
    public eraseProfileData(command: EraseProfileData, engine: RegisteredEngine): void {
        this.guests.awaitErasure(command.erasureId, engine);
        this.guests.send("erase", command.erasureId, command.profileId);
    }

    // #endregion

    // #region Actions - Nothing to do

    // The host carries no other page, download, extension, prompt or site data
    // work, so each of these meets nothing, as the comparison always had it.

    public adoptOfferedPage(): void {}
    public approveEngineDownload(): void {}
    public cancelEngineDownload(): void {}
    public changeEngineExtension(): void {}
    public checkBeforeUnload(): void {}
    public downloadExtension(): void {}
    public dropStagedLink(): void {}
    public endExtensionInstall(): void {}
    public eraseBrowsingData(): void {}
    public eraseSiteData(): void {}
    public exitPictureInPicture(): void {}
    public goToHistoryEntry(): void {}
    public groupPages(): void {}
    public installExtensionPackage(): void {}
    public listEngineExtensions(): void {}
    public moveEngineExtensionPin(): void {}
    public pauseEngineDownload(): void {}
    public readSiteCookies(): void {}
    public readSiteData(): void {}
    public recoverPage(): void {}
    public rejectOfferedPage(): void {}
    public removeEngineDownload(): void {}
    public resumeEngineDownload(): void {}
    public setEngineExtensionSites(): void {}
    public settleAuthentication(): void {}
    public settleDownloadDestination(): void {}
    public settleExtensionInstall(): void {}
    public settlePermission(): void {}
    public settleScriptDialog(): void {}
    public stageNavigation(): void {}
    public writeSiteCookies(): void {}

    // #endregion
}
