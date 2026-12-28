import { tick, untrack } from "svelte";
import { SvelteMap } from "svelte/reactivity";

import {
    DiscardStagedLink,
    LoadAddress,
    MovePage,
    NativeView,
    OpenPage,
    type PeekRequested,
    PromoteTransientPage,
    ReleasePage,
    StageLink,
    TabPlacement,
    TransientPresentation,
} from "@ohm/contracts";
import type { ShellLinkBounds, ShellLinkPull } from "@ohm/core-client";

import type { Session } from "../Session";
import { SpaceAccess } from "../spaces/SpaceAccess";
import { EmbeddedPageSurfaces } from "./EmbeddedPageSurfaces";
import { sampleAddress } from "./peek-sample";
import type { PeekLayerModel } from "./PeekLayerModel.svelte";
import { ShownPage } from "./ShownPage";
import { SpaceCards } from "./SpaceCards";
import type { WindowContents } from "./WindowContents.svelte";
import { WindowLinkPull } from "./WindowLinkPull.svelte";

// #region Types

/** A Peek the window shows: a page the core opened for a link, over the page that followed it. */
export interface Peek {
    /** The Peek's own page, transient until it is kept as a tab. */
    readonly pageId: string;
    readonly sourcePageId: string | null;
    readonly sourceTabId: string;
    /** The Space the link was followed in, which Open In keeps the page in. */
    readonly spaceId: string;
    readonly url: string;
    readonly source: DOMRectReadOnly | null;
    readonly pull?: WindowLinkPull;
}

/** The presentation lifecycle shared by the window and each mounted Peek. */
export interface PeekExit {
    readonly isPromoting: boolean;
    returnsToSource(pageId: string): boolean;
    mounted(pageId: string, layer: PeekLayerModel): () => void;
    onComplete(pageId: string): void;
}

// #endregion

/**
 * Keeps a Peek with its source tab and Space, as the Mac's transient browsing
 * coordinator does, and owns return-to-source and tab handoff.
 */
export class WindowPeek implements PeekExit {
    // #region Variables

    private readonly session: Session;
    private readonly contents: WindowContents;
    private readonly peeks = new SvelteMap<string, Peek>();
    private readonly layers = new Map<string, PeekLayerModel>();
    private returning = $state.raw<Peek | null>(null);
    private readonly committedPages = new SvelteMap<string, boolean>();
    private readonly paintedPages = new SvelteMap<string, boolean>();
    private readonly openings = new Map<string, string>();
    private promoting = $state.raw<Peek | null>(null);
    private interruption: AbortController | null = null;
    private linkPull: WindowLinkPull | null = null;
    private linkPullPreference: boolean | undefined;

    private get shown(): Peek | null {
        const tabId = this.contents.tabId;
        const spaceId = this.contents.space?.id;
        return tabId && spaceId ? (this.peeks.get(this.sourceKey(spaceId, tabId)) ?? null) : null;
    }

    /** Whether a Peek's page is being kept as a tab, so the new tab opens no page of its own until it has. */
    public readonly adopting = { current: false };

    /** The selected tab's Peek, or the outgoing Peek while it hands off to its tab. */
    public get peek(): Peek | null {
        return this.promoting ?? this.shown;
    }

    /** Whether the Peek shows: its link's tab is the one the window shows. */
    public get isShown(): boolean {
        return this.peek !== null;
    }

    /** Whether a Peek covers the toolbar, until one going back lands in its source tab. */
    public get coversToolbar(): boolean {
        return this.shown !== null || (this.returning !== null && this.returning.sourceTabId === this.contents.tabId);
    }

    /** The page the window's page commands act on while the Peek shows, or null. */
    public get commandPageId(): string | null {
        return this.promoting ? null : (this.shown?.pageId ?? null);
    }

    public get isPromoting(): boolean {
        return this.promoting !== null;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, contents: WindowContents) {
        this.session = session;
        this.contents = contents;
        $effect(() => this.closeWhenGone());
        $effect(() => {
            const enabled = session.state.links?.dragsLinksToPeek;
            if (enabled === undefined || enabled === this.linkPullPreference) return;
            this.linkPullPreference = enabled;
            void session.shell?.setLinkPullPreference(enabled).catch(() => undefined);
        });
        $effect(() => {
            const shell = session.shell;
            if (!shell) return;
            shell.onLinkPull = (report) => this.followLinkPull(report);
            return () => {
                shell.onLinkPull = undefined;
            };
        });
    }

    // #endregion

    // #region Actions - Presenting

    /** A page asked to open a link in a Peek, which shows while the page's card is one the window shows. */
    public requested(request: PeekRequested, bounds: ShellLinkBounds | null): void {
        const source = this.session.core.state.pages.get(request.pageId);
        if (source?.tabId && this.liveCardPages().has(source.id)) {
            void this.present(
                source.spaceId,
                source.tabId,
                source.id,
                request.url,
                request.stagedLinkId,
                this.sourceBounds(source.id, bounds),
            );
        }
    }

    private followLinkPull(report: ShellLinkPull): void {
        const source = this.session.core.state.pages.get(report.pageId);
        const current = this.linkPull;
        if (report.cancelled || !source?.tabId || !this.liveCardPages().has(source.id)) {
            if (current?.follows(report)) this.endPull(current, false);
            return;
        }
        if (!report.began && current?.follows(report)) {
            current.sample(report);
            if (report.released) void this.releasePull(current);
            return;
        }
        if (!report.began || report.released) return;
        if (current) this.endPull(current, false);
        const pull = new WindowLinkPull(report);
        this.linkPull = pull;
        void this.present(source.spaceId, source.tabId, source.id, report.url, null, pull.source, pull);
    }

    private async releasePull(pull: WindowLinkPull): Promise<void> {
        const accepted = await pull.accepts(this.session).catch(() => false);
        if (this.linkPull === pull) this.endPull(pull, accepted);
    }

    private endPull(pull: WindowLinkPull, accepted: boolean): void {
        this.linkPull = null;
        if (accepted) {
            pull.dragging = false;
            return;
        }
        pull.cancelled = true;
        const presented = [...this.peeks.values()].find((peek) => peek.pull === pull);
        if (!presented) return;
        if (presented === this.shown) this.close();
        else this.remove(presented);
    }

    private sourceBounds(pageId: string, link: ShellLinkBounds | null): DOMRectReadOnly | null {
        const content = this.session.guests?.surfaces.get(pageId) ?? EmbeddedPageSurfaces.shared.known(pageId);
        if (!link || !content) return null;
        const page = document.querySelector(`embed[data-content-id="${CSS.escape(content)}"]`)?.getBoundingClientRect();
        return page ? new DOMRectReadOnly(page.left + link.x, page.top + link.y, link.width, link.height) : null;
    }

    /**
     * Opens `url`, a link on the page `pageId`, in a Peek over that page's
     * tab, as the page's context menu's Open Link in Peek does, while the
     * page's card is one the window shows.
     */
    public openLink(pageId: string, url: string): void {
        const source = this.session.core.state.pages.get(pageId);
        if (source?.tabId && this.liveCardPages().has(source.id)) {
            void this.present(source.spaceId, source.tabId, source.id, url, null);
        }
    }

    /** The engine committed the Peek's first navigation. */
    public committed(pageId: string): void {
        if ([...this.peeks.values()].some((peek) => peek.pageId === pageId)) this.committedPages.set(pageId, true);
    }

    /** The Peek's page painted its first frame. */
    public painted(pageId: string): void {
        if ([...this.peeks.values()].some((peek) => peek.pageId === pageId)) this.paintedPages.set(pageId, true);
    }

    /** Whether the engine committed the Peek's page `pageId`. */
    public hasCommitted(pageId: string): boolean {
        return this.committedPages.has(pageId) || this.session.guests?.committed.has(pageId) === true;
    }

    /** Whether the Peek's page `pageId` painted. */
    public hasPainted(pageId: string): boolean {
        return this.paintedPages.has(pageId) || this.session.guests?.painted.has(pageId) === true;
    }

    /** Floats the sample Peek over the Settings tab the window shows, as the Mac's Test Peek does. */
    public presentSample(): void {
        const space = this.contents.space;
        const tab = this.contents.tab;
        if (
            space &&
            tab?.nativeView === NativeView.settings &&
            !SpaceAccess.shared.isLocked(this.session.core, space)
        ) {
            const action = document.activeElement;
            const bounds = action instanceof HTMLButtonElement ? action.getBoundingClientRect() : null;
            const source = bounds
                ? new DOMRectReadOnly(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2)
                : null;
            void this.present(space.id, tab.id, null, sampleAddress, null, source);
        }
    }

    private async present(
        spaceId: string,
        sourceTabId: string,
        sourcePageId: string | null,
        url: string,
        stagedLinkId: string | null,
        source: DOMRectReadOnly | null = null,
        pull?: WindowLinkPull,
    ): Promise<void> {
        const { core, workspaceId, windowId } = this.session;
        const pageId = crypto.randomUUID();
        const key = this.sourceKey(spaceId, sourceTabId);
        this.openings.set(key, pageId);
        try {
            await core.send(
                OpenPage({
                    pageId,
                    workspaceId,
                    spaceId,
                    tabId: null,
                    windowId,
                    transient: TransientPresentation.peek,
                    openerPageId: sourcePageId,
                    openerTabId: null,
                }),
            );
        } catch {
            this.endOpening(key, pageId);
            this.discardLink(sourcePageId, stagedLinkId);
            return;
        }
        // The page's first load runs the link the source page staged, keeping its referrer and security.
        if (sourcePageId && stagedLinkId) {
            try {
                await core.send(StageLink({ pageId, sourcePageId, stagedLinkId, url }));
            } catch {
                this.endOpening(key, pageId);
                this.discardLink(sourcePageId, stagedLinkId);
                this.release(pageId);
                return;
            }
        }
        if (!this.endOpening(key, pageId) || pull?.cancelled || !this.sourceAvailable(spaceId, sourceTabId)) {
            this.release(pageId);
            return;
        }
        const previous = this.peeks.get(key);
        if (previous) this.remove(previous);
        this.peeks.set(key, { pageId, sourcePageId, sourceTabId, spaceId, url, source, pull });
        void core.send(LoadAddress({ pageId, url })).catch(() => undefined);
    }

    private endOpening(sourceKey: string, pageId: string): boolean {
        if (this.openings.get(sourceKey) !== pageId) return false;
        return this.openings.delete(sourceKey);
    }

    // #endregion

    // #region Actions - Closing

    /** Closes the Peek from the keyboard, as Esc and Close Tab do while it shows; answers whether one showed. */
    public closeFromKeyboard(): boolean {
        if (!this.isShown) return false;
        this.close();
        return true;
    }

    /** Closes the Peek from its own close control. */
    public closeFromPointer(): void {
        this.close();
    }

    /** A Peek that went back into its link lets its page go once it has. */
    public onComplete(pageId: string): void {
        if (this.returning?.pageId !== pageId) return;
        this.returning = null;
        this.release(pageId);
    }

    public returnsToSource(pageId: string): boolean {
        return this.returning?.pageId === pageId;
    }

    public mounted(pageId: string, layer: PeekLayerModel): () => void {
        this.layers.set(pageId, layer);
        return () => {
            if (this.layers.get(pageId) === layer) this.layers.delete(pageId);
        };
    }

    private close(): void {
        if (this.promoting) {
            // Escape cancels capture before promotion. Once the core owns the
            // new tab, its live page still needs to meet the traveling still.
            this.interruption?.abort();
            return;
        }
        const current = this.shown;
        if (!current) return;
        if (this.returning) this.onComplete(this.returning.pageId);
        this.returning = current;
        this.openings.delete(this.sourceKey(current.spaceId, current.sourceTabId));
        this.remove(current, false);
        requestAnimationFrame(() => {
            if (!this.isShown) ShownPage.focus();
        });
    }

    private remove(peek: Peek, releases = true): void {
        const key = this.sourceKey(peek.spaceId, peek.sourceTabId);
        if (this.peeks.get(key) === peek) this.peeks.delete(key);
        if (releases) this.release(peek.pageId);
    }

    /** A Peek whose page closed itself, or whose link's tab left, goes at once even offscreen. */
    private closeWhenGone(): void {
        const state = this.session.state;
        const promoting = this.promoting;
        for (const peek of this.peeks.values()) {
            if (peek === promoting) continue;
            const closed = state.closedTransientPages.has(peek.pageId) || !state.pages.has(peek.pageId);
            const orphaned = !this.sourceAvailable(peek.spaceId, peek.sourceTabId);
            if (closed || orphaned) untrack(() => this.remove(peek, !closed));
        }
    }

    // #endregion

    // #region Actions - Keeping

    /**
     * Keeps the Peek's page as a tab of `spaceId`, which the window then
     * shows: the tab takes the live page where it can, or loads it afresh.
     */
    public async promote(spaceId: string): Promise<void> {
        const current = this.shown;
        if (!current || this.adopting.current) return;
        const layer = this.layers.get(current.pageId);
        const interruption = new AbortController();
        this.interruption = interruption;
        this.adopting.current = true;
        this.promoting = current;
        const { core, workspaceId, windowId } = this.session;
        let kept = false;
        try {
            await layer?.preparePromotion(interruption.signal);
            if (interruption.signal.aborted || this.shown !== current) return;
            this.interruption = null;
            await core.send(
                PromoteTransientPage({
                    workspaceId,
                    windowId,
                    pageId: current.pageId,
                    spaceId,
                    placement: TabPlacement.current,
                }),
            );
            const outcome = core.state.promotedTransientPages.get(current.pageId);
            if (!outcome) return;
            kept = true;
            this.remove(current, false);
            await tick();
            const flight = layer?.flyToTab(outcome.tabId);
            const adopted = await core
                .send(
                    outcome.adoptsPage
                        ? MovePage({ pageId: current.pageId, workspaceId, spaceId, tabId: outcome.tabId, windowId })
                        : ReleasePage({ pageId: current.pageId, keepsState: false }),
                )
                .then(
                    () => outcome.adoptsPage,
                    () => {
                        this.release(current.pageId);
                        return false;
                    },
                );
            this.adopting.current = false;
            this.contents.entered();
            await layer?.completePromotion(outcome.tabId, current.pageId, adopted, flight);
        } catch {
            // A refused promotion leaves the Peek as it was.
        } finally {
            this.interruption = null;
            this.promoting = null;
            this.adopting.current = false;
            if (kept) {
                this.forgetReadiness(current.pageId);
                requestAnimationFrame(() => ShownPage.focus());
            } else {
                layer?.resetPromotion();
                this.contents.entered();
            }
        }
    }

    // #endregion

    // #region Actions - Pages

    private release(pageId: string): void {
        this.forgetReadiness(pageId);
        void this.session.core.send(ReleasePage({ pageId, keepsState: false })).catch(() => undefined);
    }

    private forgetReadiness(pageId: string): void {
        this.committedPages.delete(pageId);
        this.paintedPages.delete(pageId);
    }

    private discardLink(sourcePageId: string | null, stagedLinkId: string | null): void {
        if (!sourcePageId || !stagedLinkId) return;
        void this.session.core.send(DiscardStagedLink({ sourcePageId, stagedLinkId })).catch(() => undefined);
    }

    private sourceAvailable(spaceId: string, tabId: string): boolean {
        const space = this.session.core.state.workspaces.get(this.session.workspaceId)?.spaces.get(spaceId);
        return (
            !!space &&
            !SpaceAccess.shared.isLocked(this.session.core, space) &&
            space.tabs.some((tab) => tab.id === tabId)
        );
    }

    private sourceKey(spaceId: string, tabId: string): string {
        return `${spaceId}:${tabId}`;
    }

    /** The live pages of the cards the window shows. */
    private liveCardPages(): Set<string> {
        const space = this.contents.space;
        const cards = space ? SpaceCards.inSpace(this.contents.window, space.id, this.contents.tabId).tabIds : [];
        return new Set(cards.flatMap((tabId) => this.contents.pageOf(tabId)?.id ?? []));
    }

    // #endregion
}
