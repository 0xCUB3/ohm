import {
    AllowPagePopups,
    type BlockedPopupEvent,
    BlockedPopupEvent as Events,
    type BlockedPopupNotice,
    type BlockedPopupPageState,
    BlockedPopupPageStateStatics,
    BlockedPopupTransition,
    EnginePresentationResponder,
    type PageNavigationStarted,
    type PageState,
    type PopupBlocked,
    PopupPresentation,
    SetSitePermission,
    ShowBlockedPopups,
    type SiteControlTarget,
    SiteDecision,
    type SiteOrigin,
    SitePermission,
    type SitePermissionDecision,
} from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import { FollowedStore } from "../core/FollowedStore";
import type { Session } from "../Session";
import { AcceptedSiteAction } from "./SiteControl/AcceptedSiteAction";

// #region Types

/** Presentation and captured document for the one held indication a page may show. */
export interface PagePopupNotice {
    readonly target: SiteControlTarget;
    readonly presentation: BlockedPopupNotice;
}

/** The transition state and prepared presentation for a document. */
interface PopupDocument {
    readonly state: BlockedPopupPageState;
    readonly notice: PagePopupNotice | null;
}

/** The last document and ledger revision queued for a page. */
interface PopupSynchronization {
    readonly target: SiteControlTarget;
    readonly revision: number;
}

// #endregion

/**
 * The pop-ups each page's engine blocked, and Ohm's pop-up choice applied
 * to each page's engine, as the Mac's page keeps them
 * (PlatformPage+BlockedPopups). The core's notice rules
 * (`BlockedPopupTransition`) decide every state, so a page never stacks
 * indications in one document; the core's choice for the site
 * (`SiteDecision`) is what each page's engine enforces (`SetSitePermission`).
 */
export class BlockedPopups extends EnginePresentationResponder<Pick<Session, "core" | "workspaceId">, Promise<void>> {
    // #region Static Variables

    /** The notices and engine decisions the window shares. */
    public static readonly shared = new BlockedPopups();

    // #endregion

    // #region Variables

    /** The last notice state for each reporting page. */
    private readonly states: Map<string, PopupDocument>;
    /** The permission last applied to each page's engine. */
    private readonly applied: Map<string, boolean>;
    /** The document and permission ledger revision last queued for each page. */
    private readonly scheduled: Map<string, PopupSynchronization>;
    /** The pending engine work for each page. */
    private readonly queues: Map<string, Promise<void>>;
    /** The window readers following notice changes. */
    private readonly listeners: Set<() => void>;
    /** The reactive reader for the notice revision. */
    private readonly readVersion: FollowedStore<number>;
    /** The revision observed by notice readers. */
    private version: number;

    // #endregion

    // #region Constructors

    /** Initializes the window’s notice ledger and its reactive reader. */
    private constructor() {
        super();
        this.states = new Map();
        this.applied = new Map();
        this.scheduled = new Map();
        this.queues = new Map();
        this.listeners = new Set();
        this.version = 0;
        this.readVersion = new FollowedStore(
            (listener) => this.subscribe(listener),
            () => this.version,
        );
    }

    // #endregion

    // #region Actions - Presentation

    /** Follows changes to the notices the window shows. */
    private subscribe(listener: () => void): () => void {
        this.listeners.add(listener);
        return () => this.listeners.delete(listener);
    }

    /** The prepared notice, if it still belongs to the published document. */
    public notice(core: OhmKernel, pageId: string): PagePopupNotice | null {
        void this.readVersion.current;
        const notice = this.states.get(pageId)?.notice;
        return notice && new AcceptedSiteAction(core, notice.target).isCurrent ? notice : null;
    }

    /** Clears the page's notice in order with its other queued work. */
    public override pageNavigationStarted(presentation: PageNavigationStarted): Promise<void> {
        return this.enqueue(presentation.pageId, () => this.clear(presentation.pageId));
    }

    /** Prepares a notice only for the reporting page and its current origin. */
    public override popupBlocked(
        presentation: PopupBlocked,
        { core, workspaceId }: Pick<Session, "core" | "workspaceId">,
    ): Promise<void> | undefined {
        const known = core.state.pages.get(presentation.pageId);
        if (known?.workspaceId !== workspaceId) return;
        const target = AcceptedSiteAction.targetFor(known);
        if (!target?.origin || known.live.url !== presentation.pageUrl) return;
        const origin = target.origin;
        return this.enqueue(presentation.pageId, async () => {
            if ((await this.decision(core, target.spaceId, origin)).grants) return;
            await this.apply(core, target, Events.blocked, String(target.documents), origin);
        });
    }

    // #endregion

    // #region Actions - Permission synchronization

    /** Reapplies the ledger when a page's document or the saved decisions change. */
    public synchronizePages(core: OhmKernel, pages: readonly PageState[], revision: number): void {
        for (const page of pages) {
            const target = AcceptedSiteAction.targetFor(page);
            if (!target) continue;
            const previous = this.scheduled.get(page.id);
            const sameDocument =
                previous?.target.documents === target.documents &&
                previous.target.spaceId === target.spaceId &&
                previous.target.windowId === target.windowId &&
                AcceptedSiteAction.sameOrigin(previous.target.origin, target.origin);
            if (sameDocument && previous?.revision === revision) continue;
            this.scheduled.set(page.id, { target, revision });
            void this.enqueue(page.id, async () => {
                await this.synchronize(core, target, !sameDocument);
            });
        }
        for (const pageId of this.scheduled.keys()) {
            if (core.state.pages.has(pageId)) continue;
            this.scheduled.delete(pageId);
            this.applied.delete(pageId);
            this.clear(pageId);
        }
    }

    /** Saves the allowance before asking the engine to show the held pop-ups. */
    public allow(core: OhmKernel, notice: PagePopupNotice): Promise<void> {
        const { target } = notice;
        return this.enqueue(target.pageId, async () => {
            if (this.notice(core, target.pageId) !== notice || !notice.presentation.allowTitle) return;
            if (!(await core.sendQuietly(AllowPagePopups({ target })))) return;
            const action = new AcceptedSiteAction(core, target);
            if (!(await this.applyPermission(action, target.pageId, true))) return;
            const opened = await action.request(ShowBlockedPopups({ pageId: target.pageId }));
            await this.apply(core, target, Events.permissionAllowed);
            if (opened) await this.apply(core, target, Events.popupAllowed);
        });
    }

    /** Applies the ledger's choice to the engine and follows it in the waiting notice. */
    private async synchronize(core: OhmKernel, target: SiteControlTarget, always: boolean): Promise<void> {
        const action = new AcceptedSiteAction(core, target);
        if (!action.isCurrent) return;
        const { origin, pageId, spaceId } = target;
        const allows = origin ? (await this.decision(core, spaceId, origin)).grants : false;
        if (always || this.applied.get(pageId) !== allows) await this.applyPermission(action, pageId, allows);
        const notice = this.notice(core, pageId);
        if (origin && notice && action.isCurrent)
            await this.apply(core, target, allows ? Events.permissionAllowed : Events.permissionBlockedAgain);
    }

    /** Applies a remembered choice only to the document that it was read for. */
    private async applyPermission(action: AcceptedSiteAction, pageId: string, allows: boolean): Promise<boolean> {
        const applied = await action.request(
            SetSitePermission({
                pageId,
                permission: SitePermission.popups,
                allowed: allows ? true : null,
            }),
        );
        if (!applied || !action.isCurrent) {
            this.applied.delete(pageId);
            return false;
        }
        this.applied.set(pageId, allows);
        return true;
    }

    /** Asks the core for the saved decision for this origin and Space. */
    private async decision(core: OhmKernel, spaceId: string, origin: SiteOrigin): Promise<SitePermissionDecision> {
        const answer = await core.query(
            SiteDecision({ spaceId, origin, permission: SitePermission.popups, detail: null }),
        );
        return answer.decision;
    }

    // #endregion

    // #region Actions - State

    /** Drops the old document's notice when its engine begins a navigation. */
    private clear(pageId: string): void {
        if (!this.states.delete(pageId)) return;
        this.changed();
    }

    /** Prepares the core's next notice and publishes only while the document is current. */
    private async apply(
        core: OhmKernel,
        target: SiteControlTarget,
        event: BlockedPopupEvent,
        documentIdentifier: string | null = null,
        origin: SiteOrigin | null = null,
    ): Promise<void> {
        const action = new AcceptedSiteAction(core, target);
        if (!action.isCurrent) return;
        const { pageId } = target;
        const current = this.states.get(pageId)?.state ?? BlockedPopupPageStateStatics.empty;
        const answer = await core.query(BlockedPopupTransition({ state: current, event, documentIdentifier, origin }));
        if (!answer.state || !action.isCurrent) return;
        const state = answer.state;
        const presentation =
            state.status && state.origin
                ? await core.query(PopupPresentation({ status: state.status, origin: state.origin }))
                : null;
        if (!action.isCurrent) return;
        this.states.set(pageId, { state, notice: presentation ? { target, presentation } : null });
        this.changed();
    }

    /** Tells the window when a notice has changed. */
    private changed(): void {
        this.version++;
        for (const listener of this.listeners) listener();
    }

    /** Serializes engine work for one page. */
    private enqueue(pageId: string, work: () => void | Promise<void>): Promise<void> {
        const next = (this.queues.get(pageId) ?? Promise.resolve()).then(work, work);
        this.queues.set(
            pageId,
            next.catch(() => undefined),
        );
        return next;
    }

    // #endregion
}
