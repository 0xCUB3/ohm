import {
    ClearPageSiteData,
    type CopiedLink,
    PerformCommand,
    PerformSiteControlAction,
    ReloadPage,
    SettingsDestination,
    type ShortcutCommand,
    type SiteBlockingReading,
    type SiteControlActionReading,
    type SiteControlDataAction,
    type SiteControlTarget,
    type StoreListingInstall,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import { WindowSettings } from "../../settings/WindowSettings";
import { WindowClipboard } from "../../WindowClipboard";
import { WindowNotices } from "../../WindowNotices";
import { BlockedPopups, type PagePopupNotice } from "../BlockedPopups";
import { SiteDataAnswers } from "../SiteDataAnswers";
import { AcceptedSiteAction } from "./AcceptedSiteAction";
import { SiteControlCommit } from "./SiteControlCommit";
import type { SiteControlsPopover } from "./SiteControlsPopover.svelte";

/** Performs the panel's typed controls while keeping native effects on their accepted document. */
export class SiteControlPanelActions {
    // #region Variables

    private readonly session: Session;
    private readonly popover: SiteControlsPopover;

    // #endregion

    // #region Constructors

    /** Takes the owning window and its panel presentation. */
    public constructor(session: Session, popover: SiteControlsPopover) {
        this.session = session;
        this.popover = popover;
    }

    // #endregion

    // #region Actions - Controls

    /** Runs a catalog action for the document which offered it. */
    public press(reading: SiteControlActionReading, target: SiteControlTarget): void {
        const context = this.popover.context(target.pageId);
        if (!context || !reading.isAvailable) return;
        if (!reading.action.keepsSiteControlsOpen) this.popover.close();
        void this.session.core.sendQuietly(PerformSiteControlAction({ action: reading.action, context, target }));
    }

    /** Runs a command belonging to the current page's controls. */
    public command(command: ShortcutCommand, target: SiteControlTarget, closes = false): void {
        const core = this.session.core;
        const context = this.popover.context(target.pageId);
        if (!context || !new AcceptedSiteAction(core, target).isCurrent) return;
        if (closes) this.popover.close();
        void core.sendQuietly(PerformCommand({ command, context }));
    }

    /** Opens Settings on the existing content blocking page. */
    public blockingSettings(): void {
        this.popover.close();
        WindowSettings.of(this.session)?.openPage(SettingsDestination.adBlocking);
    }

    /** Changes the ledger, then reloads the exact document the switch was drawn for. */
    public async block(reading: SiteBlockingReading, target: SiteControlTarget): Promise<void> {
        const action = new AcceptedSiteAction(this.session.core, target);
        if (!action.isCurrent) return;
        if (await new SiteControlCommit(this.session).send(reading.switch.toggle)) {
            await action.request(ReloadPage({ pageId: target.pageId, bypassesCache: false }));
        }
    }

    /** Clears the captured site's data and reports the result of the erasure. */
    public async clear(row: SiteControlDataAction): Promise<void> {
        this.popover.close();
        const { core } = this.session;
        const { target, category } = row.request;
        const requestId = crypto.randomUUID();
        if (!(await core.sendQuietly(ClearPageSiteData({ target, category, requestId })))) return;
        const cleared = await new SiteDataAnswers(core).deletion(requestId);
        const action = new AcceptedSiteAction(core, target);
        await action.request(ReloadPage({ pageId: target.pageId, bypassesCache: true }));
        WindowNotices.shared.post({
            message: (cleared ? category.clearedTitle : category.failedTitle) ?? category.title,
            symbol: cleared ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
        });
    }

    /** Saves the permission for this notice before the blocked-popup handler asks the engine to open it. */
    public allow(notice: PagePopupNotice): void {
        void BlockedPopups.shared.allow(this.session.core, notice);
    }

    /** Copies the same core-cleaned link the QR code represents. */
    public copyLink(link: CopiedLink): void {
        new WindowClipboard(this.session.shell).copyLinks([link]);
    }

    /** Opens the normal native certificate viewer. */
    public review(): void {
        this.popover.close();
        this.popover.certificate.review();
    }

    // #endregion

    // #region Actions - Extensions

    /** Runs an engine-owned extension tile after closing the panel. */
    public runExtension(run: () => void): void {
        this.popover.close();
        requestAnimationFrame(run);
    }

    /** Opens the window's existing Extensions settings. */
    public manage(): void {
        this.popover.close();
        WindowSettings.of(this.session)?.openExtensions();
    }

    /** Starts the existing store listing flow from the captured offer. */
    public install(offer: StoreListingInstall): void {
        this.popover.close();
        const { target, extensionId } = offer;
        requestAnimationFrame(() =>
            new AcceptedSiteAction(this.session.core, target).installListing(this.session, extensionId),
        );
    }

    // #endregion
}
