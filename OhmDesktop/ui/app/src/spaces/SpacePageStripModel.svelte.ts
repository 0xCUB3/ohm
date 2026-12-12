import { type Snippet, untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

import type { SpaceState } from "@ohm/contracts";

import type { LeafStyle } from "./PagerLeafMotion";
import type { PagerFrame, SpacePager } from "./SpacePager";
import type { SpacePaints } from "./SpacePaints.svelte";
import { SpaceSwipe } from "./SpaceSwipe";
import type { TouchpadPhases } from "./TouchpadPhases";

// #region Types

/** The window's sidebar pages and their rendering context. */
export interface SpacePageStripProps {
    readonly spaces: readonly SpaceState[];
    readonly liveId: string;
    readonly paints: SpacePaints;
    readonly gestureArea: HTMLElement | null | undefined;
    readonly render: Snippet<[space: SpaceState, live: boolean]>;
}

// #endregion

/** Holds the sidebar's live and prepared pages on the Mac's SpacePagerViewport clock. */
export class SpacePageStripModel {
    // #region Variables

    private readonly input: { readonly current: SpacePageStripProps };

    private get props(): SpacePageStripProps {
        return this.input.current;
    }
    private readonly pager: SpacePager;
    private readonly pages = new Map<string, HTMLDivElement>();
    private readonly frame = $derived.by(() => this.pager.read());
    private readonly shownIds = $derived.by(() => this.shown.map((space) => space.id).join());

    /** The element that supplies the width of one page. */
    public strip = $state<HTMLDivElement>();

    /** Whether the pager is moving the pages. */
    public readonly moving = $derived(!this.frame.phase.isAtRest);

    /** The shown page, any page the pager has on screen, and the prepared neighbors. */
    public readonly shown = $derived.by(() =>
        [...new Set([...this.frame.pages, this.props.liveId, ...this.frame.prepared])]
            .map((id) => this.props.spaces.find((space) => space.id === id))
            .filter((space): space is SpaceState => !!space),
    );

    // #endregion

    // #region Constructors

    /** Follows the strip's size, frame, and gesture area in their original order. */
    public constructor(input: { readonly current: SpacePageStripProps }, pager: SpacePager, phases: TouchpadPhases) {
        this.input = input;
        this.pager = pager;
        $effect(() => {
            const element = this.strip;
            if (!element) return;
            const measure = (): void => pager.setWidth(element.getBoundingClientRect().width);
            measure();
            const observer = new ResizeObserver(measure);
            observer.observe(element);
            return () => observer.disconnect();
        });

        $effect(() => {
            const liveId = this.props.liveId;
            void this.shownIds;
            return untrack(() => pager.subscribeFrames((current) => this.place(current, liveId)));
        });

        $effect(() => {
            const area = this.props.gestureArea;
            if (!area) return;
            return untrack(() => new SpaceSwipe(pager, phases, area).listen());
        });
    }

    // #endregion

    // #region Actions - Pages

    /** Whether the window shows this Space. */
    public isLive(space: SpaceState): boolean {
        return space.id === this.props.liveId;
    }

    /** Whether this page is ineligible for sidebar input. */
    public isInert(live: boolean): boolean {
        return !live || this.moving;
    }

    /** The ink class from this Space's own paint. */
    public inkClass(space: SpaceState): string {
        return this.props.paints.toneOf(space).readsLight ? "reads-light" : "reads-dark";
    }

    /** Enrolls a mounted page in the strip's frame writes until it leaves. */
    public page(id: string): Attachment<HTMLDivElement> {
        return (element) =>
            untrack(() => {
                this.pages.set(id, element);
                return () => {
                    this.pages.delete(id);
                };
            });
    }

    private place(frame: PagerFrame, liveId: string): void {
        const settle = frame.phase.timeline(this.pager);
        const sharing = this.sharingBandWith(frame);
        for (const [id, element] of this.pages) {
            const band = this.bandOf(id);
            const keepsBand = sharing !== null && id === frame.originId;
            if (band) this.placeBand(band, id, frame, keepsBand, id === sharing);
            if (settle) {
                this.pager.leaves.animate(element, settle, (at) => this.style(id, at, liveId, keepsBand));
                continue;
            }
            this.pager.leaves.stop(element);
            this.pager.leaves.apply(element, this.style(id, frame, liveId, keepsBand));
        }
    }

    /** As SpaceSidebarBands does, hold the matching top band while its pages move beneath it. */
    private sharingBandWith(frame: PagerFrame): string | null {
        if (frame.phase.isAtRest || !frame.originId || frame.pages.length !== 2) return null;
        const origin = this.props.spaces.find((space) => space.id === frame.originId);
        const neighbor = frame.pages.find((id) => id !== frame.originId);
        const destination = this.props.spaces.find((space) => space.id === neighbor);
        if (!origin || !destination || origin.profileId !== destination.profileId) return null;
        if ((origin.pinOwnerId ?? origin.id) !== (destination.pinOwnerId ?? destination.id)) return null;
        const from = this.bandOf(origin.id);
        const to = this.bandOf(destination.id);
        return from?.childElementCount && to?.childElementCount ? destination.id : null;
    }

    private bandOf(id: string): HTMLElement | null | undefined {
        return this.pages.get(id)?.querySelector<HTMLElement>(":scope > .sidebar-pinned-band");
    }

    private placeBand(band: HTMLElement, id: string, frame: PagerFrame, stays: boolean, duplicates: boolean): void {
        const settle = frame.phase.timeline(this.pager);
        if (settle && stays) {
            this.pager.leaves.animate(band, settle, (at) => this.bandStyle(id, at, stays, duplicates));
            return;
        }
        this.pager.leaves.stop(band);
        this.pager.leaves.apply(band, this.bandStyle(id, frame, stays, duplicates));
    }

    private bandStyle(id: string, frame: PagerFrame, stays: boolean, duplicates: boolean): LeafStyle {
        const offset = stays ? this.offset(id, frame.order.indexOf(id), frame) : 0;
        return {
            hidden: duplicates,
            transform: offset === 0 ? "" : `translateX(${-offset * 100}%)`,
        };
    }

    private style(id: string, frame: PagerFrame, liveId: string, keepsBand: boolean): LeafStyle {
        const index = frame.order.indexOf(id);
        // A prepared neighbor stays drawn on its own layer, unseen and inert.
        if (id !== liveId && id !== frame.originId && !frame.pages.includes(id) && frame.prepared.includes(id)) {
            return { opacity: "0", transform: "", willChange: "transform, opacity" };
        }
        if (index < 0 || (frame.phase.isAtRest && id !== frame.originId && id !== liveId)) return { hidden: true };
        const offset = this.offset(id, index, frame);
        return {
            hidden: !keepsBand && Math.abs(offset) >= 1,
            transform: offset === 0 ? "" : `translateX(${offset * 100}%)`,
            // At rest, lifted rows and the lists' fan can stay fixed in the window.
            willChange: frame.phase.isAtRest ? "" : "transform",
        };
    }

    private offset(id: string, index: number, frame: PagerFrame): number {
        return frame.phase.isAtRest
            ? id === frame.originId
                ? 0
                : 1
            : this.pager.placedIndex(index, frame.position, frame.order.length) - frame.position;
    }

    // #endregion
}
