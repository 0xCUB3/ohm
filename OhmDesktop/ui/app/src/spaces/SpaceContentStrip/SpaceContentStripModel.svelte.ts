import { type Snippet, untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

import type { SpaceState } from "@ohm/contracts";

import { Timed } from "../../animation/Timed";
import type { WindowAppearance } from "../../appearance/WindowAppearance.svelte";
import type { LeafStyle } from "../PagerLeafMotion";
import type { PagerFrame, SpacePager } from "../SpacePager";
import type { SpacePaints } from "../SpacePaints.svelte";
import { ContentStripOrder } from "./ContentStripOrder";

// #region Types

/** The window supplies the cards, appearance and focus handoff. */
export interface SpaceContentStripProps {
    readonly spaces: readonly SpaceState[];
    /** Whether cards embed their pages' surfaces, as inside Ohm's own window. */
    readonly embedsPages: boolean;
    /** The Space the window shows, whose card is the live one. */
    readonly liveId: string;
    readonly appearance: WindowAppearance;
    /** The paint each Space wears in this window, whose tone its card reads in. */
    readonly paints: SpacePaints;
    /** The pinned tab each Space shows, for the Spaces that show one. */
    readonly shownPins: ReadonlyMap<string, string>;
    /** Hands the keyboard to the live card when the strip rests with nothing else holding it. */
    readonly onRest: () => void;
    readonly render: Snippet<[space: SpaceState, live: boolean]>;
    /** What lies over the page area, wherever the strip stands, such as a Peek. */
    readonly toolbar?: Snippet;
    readonly children?: Snippet;
}

// #endregion

/** Moves the window's page cards with the sidebar, as the Mac's SpaceContentPagerView. */
export class SpaceContentStripModel {
    // #region Variables

    private readonly input: { readonly current: SpaceContentStripProps };

    private get props(): SpaceContentStripProps {
        return this.input.current;
    }
    private readonly pager: SpacePager;
    private readonly frame = $derived.by(() => this.pager.read());
    private readonly pages = new Map<string, HTMLDivElement>();
    private readonly warming = new Map<string, HTMLDivElement>();
    private readonly cardAttachments = new Map<string, Attachment<HTMLDivElement>>();
    private wasMoving = false;
    private dissolving = $state.raw<PagerFrame["dissolve"]>(null);
    // Read the motion choice afresh when the pager changes phase.
    private readonly slides = $derived.by(
        () => (this.pager.read(), this.props.appearance.current.animatesSpacePages && !Timed.reducesMotion()),
    );
    private readonly dissolve = $derived.by(() => (this.slides ? null : this.frame.dissolve));
    private readonly leaving = $derived.by(() =>
        this.dissolving && this.dissolving.from !== this.props.liveId ? this.dissolving.from : null,
    );
    private readonly shownIds = $derived.by(() => this.shown.map((space) => space.id).join());
    private readonly pins = $derived.by(() => [...this.props.shownPins].join());

    /** Whether cards are moving and take no input. */
    public readonly moving = $derived.by(() => !this.frame.phase.isAtRest);

    /** The live, departing, and prepared Spaces that have cards on the strip. */
    public readonly shown = $derived.by(() =>
        [
            ...new Set([
                ...this.frame.pages,
                this.props.liveId,
                ...(this.leaving ? [this.leaving] : []),
                ...this.frame.prepared,
            ]),
        ]
            .map((id) => this.props.spaces.find((space) => space.id === id))
            .filter((space): space is SpaceState => !!space),
    );

    // #endregion

    // #region Constructors

    /** Follows the pager and lets the shown card receive focus once it is at rest. */
    public constructor(input: { readonly current: SpaceContentStripProps }, pager: SpacePager) {
        this.input = input;
        this.pager = pager;

        $effect(() => {
            const now = this.moving;
            untrack(() => {
                if (this.wasMoving && !now) {
                    const active = document.activeElement;
                    if (!active || active === document.body) this.props.onRest();
                }
                this.wasMoving = now;
            });
        });

        $effect(() => {
            const next = this.dissolve;
            if (!next || next.generation === untrack(() => this.dissolving?.generation)) return;
            this.dissolving = next;
            const timer = setTimeout(() => {
                if (this.dissolving?.generation === next.generation) this.dissolving = null;
            }, 280);
            return () => clearTimeout(timer);
        });

        $effect(() => {
            void [this.props.liveId, this.shownIds, this.pins, this.slides, this.leaving, this.props.spaces];
            return untrack(() => pager.subscribeFrames((current) => this.place(current)));
        });
    }

    // #endregion

    // #region Actions - Presentation

    /** Whether the window shows this Space. */
    public isLive(space: SpaceState): boolean {
        return space.id === this.props.liveId;
    }

    /** Whether the card takes no input at the current phase. */
    public isInert(live: boolean): boolean {
        return !live || this.moving;
    }

    /** Whether a prepared card is waiting for the pager to move it into view. */
    public waits(space: SpaceState, live: boolean): boolean {
        return !live && space.id !== this.leaving && !this.frame.pages.includes(space.id);
    }

    /** The pose and ink classes of the page's own Space. */
    public classesOf(space: SpaceState, live: boolean): (string | false)[] {
        return [
            "space-content-page",
            this.props.paints.toneOf(space).readsLight ? "reads-light" : "reads-dark",
            live && "live",
            space.id === this.leaving && "dissolving",
        ];
    }

    // #endregion

    // #region Actions - Warming

    /** Keeps one attachment per mounted card so Svelte does not warm it twice. */
    public card(id: string): Attachment<HTMLDivElement> {
        let attachment = this.cardAttachments.get(id);
        if (!attachment) {
            attachment = (element) =>
                untrack(() => {
                    // A card that comes beside one already there warms first.
                    if (this.pages.size > 0) this.warm(id, element);
                    this.pages.set(id, element);
                    return () => {
                        this.pages.delete(id);
                        this.cardAttachments.delete(id);
                    };
                });
            this.cardAttachments.set(id, attachment);
        }
        return attachment;
    }

    private warm(id: string, element: HTMLDivElement): void {
        if (!this.slides || this.warming.get(id) === element) return;
        this.warming.set(id, element);
        const release = this.pager.holdStart();
        // A card mounted for the Space meanwhile warms on its own.
        const stopWarming = (): void => {
            if (this.warming.get(id) === element) this.warming.delete(id);
        };
        const started = performance.now();
        let frames = 0;
        // A page embedded as the card mounted has laid out once the next frame comes.
        let laidOut = !!element.querySelector("embed[data-content-id]");
        const check = (): void => {
            if (!element.isConnected) {
                stopWarming();
                release();
                return;
            }
            frames += 1;
            // A card is ready once it has drawn in place, and its page, where it
            // shows one rather than its still, has laid out there.
            const expectsPage = this.props.embedsPages && !!element.querySelector(".page-card:not(.clear):not(.still)");
            const embedded = !!element.querySelector("embed[data-content-id]");
            if ((frames > 1 && (!expectsPage || laidOut)) || performance.now() - started > 250) {
                stopWarming();
                this.place(this.pager.frame);
                release();
                return;
            }
            // An embed that came since the last frame has laid out by the next.
            laidOut = embedded;
            requestAnimationFrame(check);
        };
        requestAnimationFrame(check);
    }

    // #endregion

    // #region Actions - Frame placement

    /** Where a card stands, or how opaque it is, at the pager's frame. */
    private cardStyle(
        id: string,
        frame: PagerFrame,
        strip: ContentStripOrder,
        liveId: string,
        slides: boolean,
        leaving: string | null,
        warming: ReadonlyMap<string, HTMLElement>,
    ): LeafStyle {
        const resting = frame.originId ?? liveId;
        const restingIndex = strip.ids.indexOf(resting);
        const selected = strip.ids.indexOf(liveId);
        const index = strip.ids.indexOf(id);
        // A card in motion gets a compositor layer of its own; at rest it gives the layer up.
        const willChange = frame.phase.isAtRest ? "" : slides ? "transform" : "opacity";
        if (warming.has(id) && !(frame.phase.isAtRest && id === resting)) {
            // In place and unseen until its page has laid out there. Its own layer
            // for opacity has the compositor draw, and so rasterize, it even unseen.
            return { transform: "", opacity: "0", zIndex: "-1", willChange: "transform, opacity" };
        }
        // The card a dissolve leaves lies over the one it shows, fading away.
        if (id === leaving) return { transform: "", zIndex: "2", willChange };
        // A Space beside the shown one waits drawn, in place and unseen, on a layer
        // of its own, for a slide to take it up: the layer is rasterized once, at
        // rest, rather than in the slide's first frames.
        if (id !== resting && !frame.pages.includes(id) && frame.prepared.includes(id)) {
            return { transform: "", opacity: "0", zIndex: "-1", willChange: "transform, opacity" };
        }
        if (frame.phase.isAtRest || index < 0) {
            // At rest only the Space the pager shows; one it hasn't taken up yet waits unseen.
            const shows = id === resting;
            return {
                transform: "",
                opacity: "",
                zIndex: shows ? "1" : "0",
                hidden: !shows,
                willChange,
            };
        }
        // A Space that shares its place with the shown one leaves that place to it.
        if (strip.yieldsPlace(index, selected)) return { hidden: true, willChange };
        if (slides) {
            // A card beyond the area stays visible to the engine: the area's clip
            // hides it, and a page that came hidden would not draw as it slides in.
            const offset = strip.offset(index, frame.position);
            return {
                transform: offset === 0 ? "" : `translateX(${offset * 100}%)`,
                opacity: "",
                zIndex: "",
                willChange,
            };
        }
        const opacity = strip.opacity(index, frame.position, restingIndex);
        return {
            transform: "",
            hidden: !(opacity > 0),
            opacity: `${opacity}`,
            zIndex: `${Math.round(strip.stacking(index, frame.position, restingIndex) * 100)}`,
            willChange,
        };
    }

    /**
     * Places each card. A slide's settle runs on the compositor, as the cards
     * hold the window's pages and shadows, which repainting each frame costs more
     * than an integrated GPU has; a swipe, a fade and rest are written each frame.
     * A card still warming, or the one a dissolve leaves, keeps its own style.
     */
    private place(frame: PagerFrame): void {
        const strip = new ContentStripOrder(this.pager, frame.order, this.props.spaces, this.props.shownPins);
        const liveId = this.props.liveId;
        const slides = this.slides;
        const leaving = this.leaving;
        const warming = this.warming;
        const settle = slides ? frame.phase.timeline(this.pager) : null;
        for (const [id, element] of this.pages) {
            if (settle && !warming.has(id) && id !== leaving) {
                this.pager.leaves.animate(element, settle, (at) =>
                    this.cardStyle(id, at, strip, liveId, slides, leaving, warming),
                );
                continue;
            }
            this.pager.leaves.stop(element);
            this.pager.leaves.apply(element, this.cardStyle(id, frame, strip, liveId, slides, leaving, warming));
        }
    }

    // #endregion
}
