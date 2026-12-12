import { getContext, untrack } from "svelte";

import { motion as tokens } from "@ohm/design";

import type { Timing } from "../animation/MotionTypes";
import type { DevPage } from "../dev-engine/DevPage.svelte";
import type { Session } from "../Session";
import { type PageStill, PageStills } from "../spaces/PageStills";
import { StripPlace } from "../spaces/SpaceContentStrip";
import { SpacePager } from "../spaces/SpacePager";
import { CardSnapHold } from "./CardSnapHold";
import { PointerHold } from "./PointerHold";
import { type CardLayout, RowMotion } from "./RowMotion";

/** Reactive inputs supplied to a page card. */
export interface PageCardSource {
    readonly pageId: string | null;
    readonly hasStartPage: boolean;
    readonly passive: boolean;
    readonly focused: boolean;
    readonly transition: Timing | undefined;
}

/** A still image held over a landing page until the woken surface has drawn. */
export interface LandingCover {
    readonly still: PageStill;
    readonly going: boolean;
}

/**
 * Coordinates a page card's layout motion registration, Space pager stills and
 * landing cover fade, and development-browser fallback frames.
 */
export class PageCardModel implements CardLayout {
    // #region Static Variables

    private static readonly coverFadeFallbackMs = 400;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly source: PageCardSource;
    private readonly strip: StripPlace | undefined;
    private shownStill: PageStill | null;

    /** The mounted `<main class="page-card">` element. */
    public card = $state<HTMLElement | undefined>(undefined);

    /** The URL of a candidate still whose dimensions did not match the card. */
    private unfit = $state<string | null>(null);

    /** The still kept over the landing page until the engine reports it drawn. */
    public cover = $state.raw<LandingCover | null>(null);

    /** Whether a pointer drag is currently holding events over the page. */
    public get held(): boolean {
        return PointerHold.shared.isHeld;
    }

    /** Whether the card lets the Space's backdrop through (Start Page or empty tab). */
    public readonly clear = $derived.by(() => this.source.hasStartPage || !this.source.pageId);

    /** Whether the Space pager is currently sliding between Spaces. */
    private readonly moving = $derived.by(() => !SpacePager.shared.read().phase.isAtRest);

    /** Whether this card waits offscreen beside the shown Space without embedding yet. */
    public readonly waiting = $derived.by(() => this.strip?.waits ?? false);

    /** Whether this card is arriving or waiting beside the pager's origin Space. */
    private readonly arriving = $derived.by(() => {
        const place = this.strip?.id ?? null;
        return place !== null && place !== SpacePager.shared.read().originId && (this.moving || this.waiting);
    });

    /** Whether this card is actively shown at rest or is the Space being slid away from. */
    private readonly shown = $derived.by(() => {
        const place = this.strip?.id ?? null;
        return !this.source.passive && (!this.moving || place === SpacePager.shared.read().originId);
    });

    /** The page id eligible for shell still capture and display, or null. */
    private readonly stillPageId = $derived.by(() => (this.session.shell && !this.clear ? this.source.pageId : null));

    /** The still candidate matching `stillPageId` while the card is arriving, or null. */
    private readonly candidate = $derived.by<PageStill | null>(() => {
        if (!this.arriving || !this.stillPageId) return null;
        void PageStills.shared.version;
        return PageStills.shared.still(this.stillPageId);
    });

    /** The fitted still currently drawn in place of the sleeping page, or null. */
    public readonly still = $derived.by<PageStill | null>(() => {
        const candidate = this.candidate;
        return candidate && this.unfit !== candidate.url ? candidate : null;
    });

    /** Whether the card embeds Chromium guest/shell surfaces rather than dev-browser iframes. */
    public get usesEmbeddedSurface(): boolean {
        return Boolean(this.session.shell || this.session.guests);
    }

    /** The development browser's frames for the pages the card keeps: every live page, or its own alone. */
    public get framedPages(): readonly DevPage[] {
        const pages = this.session.state.pages;
        this.session.engineVersion;
        const all = this.source.focused;
        const pageId = this.source.pageId;
        return [...(this.session.engine?.pages.values() ?? [])].filter(
            (page) => page.url && (page.id === pageId || (all && !!pages.get(page.id)?.tabId)),
        );
    }

    // #endregion

    // #region Constructors

    /** Creates the page card model and wires its layout, still, and cover effects. */
    public constructor(session: Session, source: PageCardSource) {
        this.session = session;
        this.source = source;
        this.strip = getContext<StripPlace | undefined>(StripPlace);
        this.shownStill = null;

        $effect(() => this.registerMotion());
        $effect(() => this.trackShownStill());
        $effect(() => this.checkCandidateFit());
        $effect(() => this.trackLandingCover());
        $effect(() => this.awaitCoverDraw());
        $effect(() => this.resetCoverOnPageChange());
        $effect(() => this.scheduleCoverRemoval());
    }

    // #endregion

    // #region Actions - Layout

    /** The motion timing used when the column row settles this card, or null to skip. */
    public timing(): Timing | null {
        if (this.source.passive || this.moving || CardSnapHold.shared.isSnapping) return null;
        return PointerHold.shared.isHeld ? { duration: 0 } : (this.source.transition ?? tokens.chrome);
    }

    /** Promotes the card to its own compositor layer while moving. */
    public started(): void {
        this.card?.style.setProperty("will-change", "transform");
    }

    /** Releases the temporary compositor layer once the card comes to rest. */
    public finished(): void {
        this.card?.style.removeProperty("will-change");
    }

    // #endregion

    // #region Actions - Stills

    /** Removes the fading cover still once its opacity transition ends or times out. */
    public coverGone(): void {
        this.cover = null;
    }

    private registerMotion(): (() => void) | void {
        const element = this.card;
        if (!element) return;
        return RowMotion.registerCard(element, this);
    }

    private trackShownStill(): (() => void) | void {
        const element = this.card;
        const id = this.stillPageId;
        if (!this.shown || !id || !element) return;
        return PageStills.shared.showing(element, id);
    }

    private checkCandidateFit(): void {
        const shownCandidate = this.candidate;
        const box = this.card?.getBoundingClientRect();
        if (!shownCandidate || !box) return;
        if (Math.abs(box.width - shownCandidate.width) > 1.5 || Math.abs(box.height - shownCandidate.height) > 1.5) {
            this.unfit = shownCandidate.url;
        }
    }

    private trackLandingCover(): void {
        const current = this.still;
        const landing = !this.arriving;
        untrack(() => {
            if (current) {
                this.shownStill = current;
                return;
            }
            const landed = this.shownStill;
            this.shownStill = null;
            if (landed && landing) this.cover = { still: landed, going: false };
        });
    }

    private awaitCoverDraw(): (() => void) | void {
        const shownCover = this.cover;
        const id = this.stillPageId;
        if (!shownCover || shownCover.going || !id) return;
        let current = true;
        void PageStills.shared.drawn(this.session.core, id).then(() => {
            if (current && this.cover && !this.cover.going) this.cover = { ...this.cover, going: true };
        });
        return () => {
            current = false;
        };
    }

    private resetCoverOnPageChange(): void {
        void this.stillPageId;
        this.cover = null;
    }

    private scheduleCoverRemoval(): (() => void) | void {
        if (!this.cover?.going) return;
        const timer = setTimeout(() => this.coverGone(), PageCardModel.coverFadeFallbackMs);
        return () => clearTimeout(timer);
    }

    // #endregion
}
