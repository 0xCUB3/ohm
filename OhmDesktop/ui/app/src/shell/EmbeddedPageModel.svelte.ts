import { untrack } from "svelte";

import { PagePhase } from "@ohm/contracts";

import type { Session } from "../Session";
import { EmbeddedPageSurfaces } from "./EmbeddedPageSurfaces";
import { PageFullscreen } from "./PageFullscreen";
import { ShownPage } from "./ShownPage";
import { PageAddressLoads } from "./Sidebar/PageAddressLoads.svelte";

/** Reactive inputs supplied to an embedded page surface. */
export interface EmbeddedPageSource {
    readonly pageId: string | null;
    readonly passive: boolean;
}

/** A resolved embedded surface pairing a page id with its Chromium content id. */
export interface EmbeddedSurface {
    readonly page: string;
    readonly content: string;
}

/**
 * Resolves the embedded Chromium surface for a live page and transfers keyboard
 * focus to the embed when the page becomes shown or focused in a Split View.
 */
export class EmbeddedPageModel {
    // #region Variables

    private readonly session: Session;
    private readonly source: EmbeddedPageSource;
    private readonly loads: PageAddressLoads | undefined;

    /** The mounted `<embed>` element for the current page surface. */
    public element = $state<HTMLEmbedElement | undefined>(undefined);

    /** The resolved surface binding currently mounted for the page, if ready. */
    public embedded = $state.raw<EmbeddedSurface | null>(null);

    /** Whether the current page is in the core's live phase. */
    private readonly live = $derived.by(() => {
        const id = this.source.pageId;
        if (!id) return false;
        this.session.coreVersion;
        return this.session.core.state.pages.get(id)?.phase === PagePhase.live;
    });

    /** The currently visible surface matching `source.pageId`, or null. */
    public get currentSurface(): EmbeddedSurface | null {
        const surface = this.embedded;
        return surface && surface.page === this.source.pageId ? surface : null;
    }

    /** Whether this very embed fills its window. */
    public get isFullscreen(): boolean {
        return PageFullscreen.includes(this.session.shell, this.shownPageId);
    }

    /** Fade a new page in after the engine can draw it, without hiding its embed. */
    public get revealed(): boolean {
        const id = this.source.pageId;
        const page = id ? this.session.state.pages.get(id) : undefined;
        return !page || !this.loads || this.loads.reveals(page);
    }

    /** The page id currently shown and interactive, or null when passive or unloaded. */
    private readonly shownPageId = $derived.by(() => {
        const surface = this.currentSurface;
        return surface && this.revealed && !this.source.passive ? surface.page : null;
    });

    // #endregion

    // #region Constructors

    /** Resolves and manages the embedded surface for `source` within `session`. */
    public constructor(session: Session, source: EmbeddedPageSource) {
        this.session = session;
        this.source = source;
        this.loads = PageAddressLoads.withinWindow();

        const initial = untrack(() => {
            const id = this.source.pageId;
            const known = id && this.live ? EmbeddedPageSurfaces.shared.known(id) : undefined;
            return known && id ? { page: id, content: known } : null;
        });
        this.embedded = initial;

        $effect(() => this.resolveSurface());
        $effect(() => this.syncFocus());
    }

    // #endregion

    // #region Actions - Lifecycle

    private resolveSurface(): (() => void) | void {
        const id = this.source.pageId;
        const isLive = this.live;
        const passive = this.source.passive;
        if (!id || !isLive) return;
        const cached = EmbeddedPageSurfaces.shared.known(id);
        if (cached && untrack(() => this.currentSurface?.content !== cached)) {
            this.embedded = { page: id, content: cached };
        }
        if (passive && cached) return;
        const resolving = new AbortController();
        void EmbeddedPageSurfaces.shared.pageContentId(this.session, id, resolving.signal).then(
            (content) => {
                if (content && !resolving.signal.aborted && this.currentSurface?.content !== content) {
                    this.embedded = { page: id, content };
                }
            },
            () => undefined,
        );
        return () => resolving.abort();
    }

    private syncFocus(): void {
        const embed = this.element;
        if (!this.shownPageId) return;
        untrack(() => {
            const active = document.activeElement;
            if (!active || active === document.body) {
                requestAnimationFrame(() => {
                    if (this.shownPageId && document.activeElement === document.body) ShownPage.focus();
                });
                return;
            }
            if (active instanceof HTMLEmbedElement && active !== embed) embed?.focus();
        });
    }

    // #endregion
}
