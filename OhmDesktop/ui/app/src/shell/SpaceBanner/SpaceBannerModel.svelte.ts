import { untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

import type { SpaceState } from "@ohm/contracts";

import type { LeafStyle } from "../../spaces/PagerLeafMotion";
import type { PagerFrame, SpacePager } from "../../spaces/SpacePager";
import type { SpacePaints } from "../../spaces/SpacePaints.svelte";

// #region Types

/** The window's current Space and the paint shared with its sidebar. */
export interface SpaceBannerProps {
    readonly spaces: readonly SpaceState[];
    readonly spaceId: string;
    readonly paints: SpacePaints;
}

// #endregion

/** Tracks the banner layers on the pager's clock, matching the Mac's SpaceBackdropBlend. */
export class SpaceBannerModel {
    // #region Variables

    private readonly input: { readonly current: SpaceBannerProps };

    private get props(): SpaceBannerProps {
        return this.input.current;
    }
    private readonly pager: SpacePager;
    private readonly layers = new Map<string, HTMLDivElement>();
    private readonly shownIds = $derived.by(() => this.shown.map((space) => space.id).join());

    /** The element whose laid-out size the banners fill. */
    public frame = $state<HTMLDivElement>();

    /** The last measured size of the banner, or null before layout. */
    public size = $state.raw<{ readonly width: number; readonly height: number } | null>(null);

    /** The layered Spaces, including the neighbors prepared beneath the visible blend. */
    public readonly shown = $derived.by(() => {
        const pager = this.pager.read();
        return [...new Set([...pager.pages, this.props.spaceId, ...pager.prepared])]
            .map((id) => this.props.spaces.find((space) => space.id === id))
            .filter((space): space is SpaceState => !!space);
    });

    // #endregion

    // #region Constructors

    /** Registers size observation and subscribes the mounted layers to the pager. */
    public constructor(input: { readonly current: SpaceBannerProps }, pager: SpacePager) {
        this.input = input;
        this.pager = pager;
        $effect(() => {
            const target = this.frame;
            if (!target) return;
            const observer = new ResizeObserver(([entry]) => {
                const { width, height } = entry.contentRect;
                if (this.size?.width !== width || this.size.height !== height) this.size = { width, height };
            });
            observer.observe(target);
            return () => observer.disconnect();
        });
        $effect(() => {
            const shownSpace = this.props.spaceId;
            void this.shownIds;
            return untrack(() => pager.subscribeFrames((current) => this.blend(current, this.layers, shownSpace)));
        });
    }

    // #endregion

    // #region Actions - Layers

    /** Registers a banner and sets its pose before its first frame. */
    public layer(id: string): Attachment<HTMLDivElement> {
        return (element) => {
            this.layers.set(id, element);
            untrack(() => this.blend(this.pager.frame, new Map([[id, element]]), this.props.spaceId));
            return () => {
                this.layers.delete(id);
            };
        };
    }

    private blend(frame: PagerFrame, layers: ReadonlyMap<string, HTMLDivElement>, spaceId: string): void {
        const settle = frame.phase.timeline(this.pager);
        for (const [id, element] of layers) {
            if (settle) {
                this.pager.leaves.animate(element, settle, (at) => this.style(id, at, spaceId));
                continue;
            }
            this.pager.leaves.stop(element);
            this.pager.leaves.apply(element, this.style(id, frame, spaceId));
        }
    }

    private style(id: string, frame: PagerFrame, spaceId: string): LeafStyle {
        const sample = frame.phase.isAtRest ? null : this.pager.interpolate(frame.position, frame.order.length);
        if (!sample) return { opacity: id === (frame.originId ?? spaceId) ? "1" : "0" };
        // Each banner is opaque before its weight is applied. The isolated
        // additive blend keeps the two weights summing to a fully painted
        // backdrop even when a reversal crosses a boundary or wraps a layer.
        const lower = id === frame.order[sample.lower] ? 1 - sample.fraction : 0;
        const upper = id === frame.order[sample.upper] ? sample.fraction : 0;
        return { opacity: `${lower + upper}` };
    }

    // #endregion
}
