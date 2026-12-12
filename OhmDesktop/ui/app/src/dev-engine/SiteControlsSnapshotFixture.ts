import {
    AllowPagePopups,
    type CertificateChain,
    type Intent,
    NavigationCommitted,
    PopupBlocked,
} from "@ohm/contracts";
import type { RegisteredEngine } from "@ohm/core-client";

import { ExtensionStore } from "../ExtensionStore";
import type { Session } from "../Session";
import { BlockedPopups } from "../shell/BlockedPopups";
import { AcceptedSiteAction } from "../shell/SiteControl/AcceptedSiteAction";
import type { DevEngine } from "./DevEngine";

// #region Types

/** The request counters and outcome of a save addressed to a stale document. */
interface RefusedPopupSave {
    readonly accepted: boolean;
    readonly permissionWrites: number;
    readonly opens: number;
}

// #endregion

/** Supplies page readings and reports that a sandboxed frame cannot produce. */
export class SiteControlsSnapshotFixture {
    // #region Variables

    private readonly development: DevEngine;
    private registered: RegisteredEngine | null;
    private certifiedAddress: string | null;
    private readonly reloadCounts: Map<string, number>;
    private readonly popupPermissionCounts: Map<string, number>;
    private readonly popupOpenCounts: Map<string, number>;

    /** The stale document save observed by the current scene. */
    private refusedPopupSave?: RefusedPopupSave;

    // #endregion

    // #region Constructors

    /** Keeps the stand-in with the development engine for this session. */
    public constructor(development: DevEngine) {
        this.development = development;
        this.registered = null;
        this.certifiedAddress = null;
        this.reloadCounts = new Map();
        this.popupPermissionCounts = new Map();
        this.popupOpenCounts = new Map();
    }

    // #endregion

    // #region Actions - Pages

    /** Takes the binding that reports the development engine's page events. */
    public bind(engine: RegisteredEngine): void {
        this.registered = engine;
    }

    /** Simulates a chain for one address before its document is opened. */
    public certify(address: string): void {
        this.certifiedAddress = address;
    }

    /** Supplies a presence-only chain to the panel. The harness has no native certificate viewer. */
    public certificates(pageId: string): CertificateChain {
        const page = this.development.pages.get(pageId);
        return { certificates: page && page.url === this.certifiedAddress ? [new Uint8Array([1])] : [] };
    }

    /** Reloads the document and reports the same navigation events as a normal frame load. */
    public reload(pageId: string): boolean {
        const page = this.development.pages.get(pageId);
        if (!page?.url || !this.registered) return false;
        this.reloadCounts.set(pageId, this.reloadCount(pageId) + 1);
        void this.development.load(page, page.url, this.registered);
        return true;
    }

    /** Reports that a frame's engine reached an address without the address palette. */
    public async navigate(pageId: string, address: string): Promise<void> {
        const page = this.development.pages.get(pageId);
        if (page && this.registered) await this.development.load(page, address, this.registered);
    }

    /** Counts the reload requests the engine received for this page. */
    public reloadCount(pageId: string): number {
        return this.reloadCounts.get(pageId) ?? 0;
    }

    /** Records the popup permission requests that actually reach the engine. */
    public wrotePopupPermission(pageId: string): void {
        this.popupPermissionCounts.set(pageId, (this.popupPermissionCounts.get(pageId) ?? 0) + 1);
    }

    /** Records attempts to open the engine's held pop-ups. */
    public triedOpeningPopups(pageId: string): void {
        this.popupOpenCounts.set(pageId, (this.popupOpenCounts.get(pageId) ?? 0) + 1);
    }

    /** Answers the observed request counts without attempting a popup. */
    public popupRequests(pageId: string): { readonly permissions: number; readonly opens: number } {
        return {
            permissions: this.popupPermissionCounts.get(pageId) ?? 0,
            opens: this.popupOpenCounts.get(pageId) ?? 0,
        };
    }

    /** Reports a site-indicator event through the window's blocked-pop-up presentation path. */
    public async blockPopup(session: Session, pageId: string): Promise<void> {
        const pageUrl = this.development.pages.get(pageId)?.url;
        if (!pageUrl) return;
        await BlockedPopups.shared.respond(PopupBlocked({ pageId, pageUrl }), session);
    }

    /** Sends the scene's next allowance with a stale document number. */
    public refuseNextPopupSave(session: Session, pageId: string): void {
        const { core } = session;
        const target = BlockedPopups.shared.notice(core, pageId)?.target;
        if (!target) throw new Error("The fixture has no current pop-up notice.");
        this.refusedPopupSave = undefined;
        const send = core.sendQuietly;
        core.sendQuietly = async (_intent: Intent): Promise<boolean> => {
            Reflect.deleteProperty(core, "sendQuietly");
            const { permissions, opens } = this.popupRequests(pageId);
            const accepted = await send.call(core, AllowPagePopups({ target: { ...target, documents: 0n } }));
            this.refusedPopupSave = { accepted, permissionWrites: permissions, opens };
            return accepted;
        };
    }

    /** Reports whether the completed refusal left the engine untouched. */
    public refusedPopupSaveStayedLocal(pageId: string): boolean | undefined {
        const save = this.refusedPopupSave;
        if (!save) return undefined;
        const { permissions, opens } = this.popupRequests(pageId);
        return !save.accepted && save.permissionWrites === permissions && save.opens === opens;
    }

    /** Captures a listing, moves within its document, and invokes the same guard as a tile click. */
    public async skipsMovedListing(session: Session, pageId: string, first: string, next: string): Promise<boolean> {
        if (!this.registered) throw new Error("The snapshot engine is not registered.");
        await this.registered.report(NavigationCommitted({ pageId, url: first, sameDocument: false }));
        const page = session.core.state.pages.get(pageId);
        const target = page && AcceptedSiteAction.targetFor(page);
        const id = page?.siteControlDocument?.listingExtensionId;
        if (!target || !id) return false;
        const action = new AcceptedSiteAction(session.core, target);
        if (!action.namesListing(id)) return false;

        await this.registered.report(NavigationCommitted({ pageId, url: next, sameDocument: true }));
        const nextId = session.core.state.pages.get(pageId)?.siteControlDocument?.listingExtensionId;
        if (!action.isCurrent || !nextId || nextId === id) return false;

        const revision = ExtensionStore.shared.version;
        action.installListing(session, id);
        return ExtensionStore.shared.version === revision;
    }

    // #endregion
}
