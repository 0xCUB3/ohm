import {
    BeginExtensionReview,
    type Change,
    ChangeExtension,
    EngineKind,
    type EnginePresentation,
    EnginePresentationResponder,
    ExtensionChange,
    type ExtensionDownloadProgressed,
    type Intent,
    ListExtensions,
    messageOfRejection,
    OpenTab,
    RefreshStoreListing,
    type SpaceState,
    type StoreInstallRequested,
    type StoreRemovalRequested,
    TabPlacement,
    ToastNotice,
} from "@ohm/contracts";
import { CoreRejection, type OhmKernel } from "@ohm/core-client";

import { Listeners } from "./core/Listeners";
import { ExtensionRemovalRequest } from "./ExtensionRemovalRequest";
import type { Session } from "./Session";
import { WindowNotices } from "./WindowNotices";

// #region Types

/**
 * An extension install this window reviews, as the Mac's
 * ChromiumExtensionInstallation: the Space it installs into, the listing it
 * came from, how much of the package has downloaded, and the other Spaces
 * the person chose to install copies in.
 */
export interface ExtensionReview {
    readonly installId: string;
    readonly spaceId: string;
    readonly extensionId: string;
    /** The Chrome Web Store listing that asked, whose button restates itself once the review ends. */
    readonly pageId: string | null;
    /** How much of the package arrived, from 0 through 1, or null before the download reports. */
    readonly downloaded: number | null;
    readonly copySpaceIds: readonly string[];
}

/** A listing's request to remove the extension it is about, which asks first. */
export interface ExtensionRemoval {
    readonly spaceId: string;
    readonly extensionId: string;
    readonly pageId: string | null;
}

// #endregion

/**
 * The window's extension installs and removals, as the Mac's
 * ChromiumExtensionStore keeps them: one review at a time, begun by a
 * Web Store listing or by Settings, answered in the window that began it.
 */
export class ExtensionStore extends EnginePresentationResponder<Session> {
    // #region Static Variables

    /** The window's extension store, shared with the install review. */
    public static readonly shared = new ExtensionStore();

    // #endregion

    // #region Variables

    private readonly listeners: Listeners;

    /** The active install review, if any. */
    public review: ExtensionReview | null;

    /** The listing removal recognized by the existing prompt presenter. */
    public removal: ExtensionRemoval | null;

    /** Advances whenever an engine says a profile's extensions changed, so lists ask again. */
    public revision: number;

    /** Advances whenever the extension store changes. */
    public version: number;

    // #endregion

    // #region Constructors

    /** Starts with no active install or removal. */
    public constructor() {
        super();
        this.listeners = new Listeners();
        this.review = null;
        this.removal = null;
        this.revision = 0;
        this.version = 0;
    }

    // #endregion

    // #region Actions - Presentations

    /** Follows changes to the install and removal, until the returned call stops listening. */
    public subscribe(listener: () => void): () => void {
        return this.listeners.subscribe(listener);
    }

    private changed(): void {
        this.version++;
        this.listeners.notify();
    }

    /** Receives a presentation with the session that owns it. */
    public presented(session: Session, presentation: EnginePresentation): void {
        this.respond(presentation, session);
    }

    /** Begins the install a listing requested, in that listing's own Space. */
    public override storeInstallRequested(request: StoreInstallRequested, session: Session): void {
        const page = session.core.state.pages.get(request.pageId);
        if (page?.workspaceId !== session.workspaceId) return;
        void this.install(session, request.extensionId, page.spaceId, [], request.pageId);
    }

    /** Asks to remove the extension a listing describes, in that listing's own Space. */
    public override storeRemovalRequested(request: StoreRemovalRequested, session: Session): void {
        const page = session.core.state.pages.get(request.pageId);
        if (page?.workspaceId !== session.workspaceId) return;
        this.askRemoval(session, page.spaceId, request.extensionId, request.pageId);
    }

    /** Updates the active review with the amount of its package received. */
    public override extensionDownloadProgressed(progress: ExtensionDownloadProgressed, _session: Session): void {
        if (this.review?.installId !== progress.installId) return;
        this.review = { ...this.review, downloaded: progress.fraction };
        this.changed();
    }

    /** Invalidates views of a changed extension registry. */
    public override extensionsChanged(): void {
        this.changedHere();
    }

    // #endregion

    // #region Actions - Installs

    /** Begins installing `extensionId` in the Space, with copies in `copySpaceIds`, and shows its review. */
    public async install(
        session: Session,
        extensionId: string,
        spaceId: string,
        copySpaceIds: readonly string[],
        pageId: string | null = null,
    ): Promise<void> {
        if (this.review) {
            // One review at a time: a second listing's button restates itself.
            if (pageId) this.refreshListing(session.core, pageId);
            return;
        }
        const installId = crypto.randomUUID();
        this.review = { installId, spaceId, extensionId, pageId, downloaded: null, copySpaceIds };
        this.changed();
        const sent = await this.send(
            session,
            BeginExtensionReview({
                installId,
                windowId: session.windowId,
                spaceId,
                pageId,
                engine: EngineKind.chromium,
                extensionId,
                copySpaceIds: [],
            }),
        );
        if (!sent) this.reviewEnded(session, installId);
    }

    /** Chooses the other Spaces the review installs copies in. */
    public chooseCopies(spaceIds: readonly string[]): void {
        if (!this.review) return;
        this.review = { ...this.review, copySpaceIds: spaceIds };
        this.changed();
    }

    /** Releases the local presentation after the core removes its review. */
    public reviewEnded(session: Session, installId: string): void {
        const review = this.review;
        if (review?.installId !== installId) return;
        this.review = null;
        this.changed();
        if (review.pageId && session.core.state.pages.has(review.pageId))
            this.refreshListing(session.core, review.pageId);
    }

    // #endregion

    // #region Actions - Registry

    /** Asks whether to remove an extension from a Space, as its menu's Remove does. */
    public askRemoval(session: Session, spaceId: string, extensionId: string, pageId: string | null = null): void {
        void new ExtensionRemovalRequest(session, { spaceId, extensionId, pageId }, this).ask();
    }

    /** Lists every extension again after a change this window made, such as a pin. */
    public changedHere(): void {
        this.revision++;
        this.changed();
    }

    /** Removes the extension a removal asked about, or leaves it, and restates the listing's button. */
    public settleRemoval(session: Session, removes: boolean): void {
        const removal = this.removal;
        if (!removal) return;
        this.removal = null;
        this.changed();
        const done = removes
            ? this.change(session, removal.spaceId, removal.extensionId, ExtensionChange.Remove)
            : Promise.resolve(false);
        void done.then(() => removal.pageId && this.refreshListing(session.core, removal.pageId));
    }

    /** Enables, disables, removes, pins or unpins an extension in the Space. */
    public change(session: Session, spaceId: string, extensionId: string, change: ExtensionChange): Promise<boolean> {
        return this.send(session, ChangeExtension({ spaceId, engine: EngineKind.chromium, extensionId, change }));
    }

    /** Lists the Space's extensions through its engine. */
    public list(session: Session, spaceId: string): Promise<readonly Change[]> {
        return session.core.send(ListExtensions({ spaceId, engine: EngineKind.chromium }));
    }

    /** Opens the extension page in the specified Space. */
    public openPage(session: Session, space: SpaceState, address: string): void {
        void session.core.sendQuietly(
            OpenTab({
                workspaceId: session.workspaceId,
                windowId: session.windowId,
                spaceId: space.id,
                tabId: crypto.randomUUID(),
                content: { address, view: null, title: null },
                placement: TabPlacement.current,
                afterTabId: null,
                shows: true,
                placesAsNewTab: true,
                savesInSavedFolder: false,
            }),
        );
    }

    // #endregion

    // #region Actions - Core

    /** Reports the refusal to change an extension in the core's words. */
    public reportRefusal(error: CoreRejection): void {
        WindowNotices.shared.postFailure(messageOfRejection(error.rejection) ?? ToastNotice.unavailable.text);
    }

    private async send(session: Session, intent: Intent, reportsRefusal = true): Promise<boolean> {
        try {
            await session.core.send(intent);
            return true;
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            if (reportsRefusal) this.reportRefusal(error);
            return false;
        }
    }

    private refreshListing(core: OhmKernel, pageId: string): void {
        void core.request(RefreshStoreListing({ pageId }));
    }

    // #endregion
}
