import { untrack } from "svelte";

import {
    type EnginePresentation,
    EnginePresentationResponder,
    type LinkHovered,
    type PageNavigationCommitted,
    type PageNavigationFailed,
    type PageNavigationStarted,
    type PageViewClosed,
} from "@ohm/contracts";

import { LinkHoverDestination } from "./LinkHoverDestination";

// #region Types

/** What a page's link hover preview displays while visible. */
export interface LinkHoverSnapshot {
    readonly destination: LinkHoverDestination;
    readonly expanded: boolean;
}

/** Reactive window state whose changes dismiss any active link hover preview. */
export interface LinkHoverDismissalSource {
    readonly shownSpaceId: string | null;
    readonly shownTabId: string | null;
    readonly overlayActive: boolean;
}

interface PendingHover {
    readonly destination: LinkHoverDestination;
    readonly ticket: number;
    appearTimer: ReturnType<typeof setTimeout> | null;
    expandTimer: ReturnType<typeof setTimeout> | null;
}

// #endregion

/**
 * Per-page link hover preview state for a browser window, matching the Mac's
 * `BrowserLinkHoverController` and `BrowserLinkHoverState`: delays appearance
 * by 1 s and expansion by a further 0.8 s, invalidating reactive views only
 * when published text or expansion actually changes.
 */
export class WindowLinkHover extends EnginePresentationResponder {
    // #region Static Variables

    /** How long the pointer rests on a link before its destination appears, as on the Mac. */
    public static readonly appearanceDelayMs = 1000;

    /** How long after appearing the preview expands from one line to up to four, as on the Mac. */
    public static readonly expansionDelayMs = 800;

    // #endregion

    // #region Variables

    private readonly dismissal: LinkHoverDismissalSource;
    private published = $state.raw<ReadonlyMap<string, LinkHoverSnapshot>>(new Map());
    private readonly pending = new Map<string, PendingHover>();
    private ticket = 0;

    // #endregion

    // #region Constructors

    /** Watches window input, focus, and navigation overlays so stale previews clear immediately. */
    public constructor(dismissal: LinkHoverDismissalSource) {
        super();
        this.dismissal = dismissal;
        $effect(() => {
            const clearAll = (): void => this.clear();
            const onMove = (event: PointerEvent): void => {
                if (!(event.target instanceof HTMLEmbedElement) && !(event.target instanceof HTMLIFrameElement)) {
                    this.clear();
                }
            };
            globalThis.addEventListener("blur", clearAll);
            globalThis.addEventListener("pointerdown", clearAll, true);
            globalThis.addEventListener("wheel", clearAll, true);
            globalThis.addEventListener("keydown", clearAll, true);
            globalThis.addEventListener("pointermove", onMove, true);
            return (): void => {
                globalThis.removeEventListener("blur", clearAll);
                globalThis.removeEventListener("pointerdown", clearAll, true);
                globalThis.removeEventListener("wheel", clearAll, true);
                globalThis.removeEventListener("keydown", clearAll, true);
                globalThis.removeEventListener("pointermove", onMove, true);
                this.clear();
            };
        });
        $effect(() => {
            void [dismissal.shownSpaceId, dismissal.shownTabId, dismissal.overlayActive];
            untrack(() => this.clear());
        });
    }

    // #endregion

    // #region Actions - Reading

    /** The visible link hover preview for `pageId`, or null when hidden or waiting out its delay. */
    public stateFor(pageId: string): LinkHoverSnapshot | null {
        return this.dismissal.overlayActive ? null : (this.published.get(pageId) ?? null);
    }

    // #endregion

    // #region Actions - Engine reports

    /** Routes one engine presentation to update or clear the affected page's hover preview. */
    public presented(presentation: EnginePresentation): void {
        this.respond(presentation);
    }

    public override linkHovered(report: LinkHovered): void {
        this.receive(report.pageId, report.url);
    }

    public override pageNavigationStarted(report: PageNavigationStarted): void {
        this.clear(report.pageId);
    }

    public override pageNavigationCommitted(report: PageNavigationCommitted): void {
        this.clear(report.pageId);
    }

    public override pageNavigationFailed(report: PageNavigationFailed): void {
        this.clear(report.pageId);
    }

    public override pageViewClosed(report: PageViewClosed): void {
        this.clear(report.pageId);
    }

    /** Records a hovered link for `pageId`, scheduling reveal and expansion, or clears when null. */
    public receive(pageId: string, url: string | null): void {
        const destination = LinkHoverDestination.parse(url);
        if (!destination || this.dismissal.overlayActive) {
            this.clear(pageId);
            return;
        }
        const existing = this.pending.get(pageId);
        if (existing?.destination.text === destination.text) return;
        this.clear(pageId);
        const ticket = ++this.ticket;
        const entry: PendingHover = { destination, ticket, appearTimer: null, expandTimer: null };
        this.pending.set(pageId, entry);
        entry.appearTimer = setTimeout(() => {
            entry.appearTimer = null;
            if (this.pending.get(pageId)?.ticket !== ticket) return;
            this.setPublished(pageId, { destination, expanded: false });
            entry.expandTimer = setTimeout(() => {
                entry.expandTimer = null;
                if (this.pending.get(pageId)?.ticket !== ticket) return;
                this.setPublished(pageId, { destination, expanded: true });
            }, WindowLinkHover.expansionDelayMs);
        }, WindowLinkHover.appearanceDelayMs);
    }

    /** Clears pending timers and published hover state for `pageId`, or for every page when omitted. */
    public clear(pageId?: string): void {
        if (pageId === undefined) {
            for (const entry of this.pending.values()) this.cancelTimers(entry);
            this.pending.clear();
            if (this.published.size > 0) this.published = new Map();
            return;
        }
        const entry = this.pending.get(pageId);
        if (entry) {
            this.cancelTimers(entry);
            this.pending.delete(pageId);
        }
        if (this.published.has(pageId)) {
            const next = new Map(this.published);
            next.delete(pageId);
            this.published = next;
        }
    }

    private cancelTimers(entry: PendingHover): void {
        if (entry.appearTimer !== null) clearTimeout(entry.appearTimer);
        if (entry.expandTimer !== null) clearTimeout(entry.expandTimer);
    }

    private setPublished(pageId: string, snapshot: LinkHoverSnapshot): void {
        const current = this.published.get(pageId);
        if (current?.destination.text === snapshot.destination.text && current.expanded === snapshot.expanded) return;
        const next = new Map(this.published);
        next.set(pageId, snapshot);
        this.published = next;
    }

    // #endregion
}
