import { getContext, setContext, tick } from "svelte";

import { motion as tokens, spacing, SpringMotion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import { PaletteListView } from "./CommandPalette/PaletteListView";

// #region Types

/** The parts of an overlay palette the morph moves. */
export interface PaletteParts {
    readonly scrim: HTMLElement;
    /** The card, which lays its contents out at rest. */
    readonly card: HTMLElement;
    readonly glass: HTMLElement;
    /** What clips the contents to the frame. */
    readonly reveal: HTMLElement;
    readonly contents: HTMLElement;
}

interface PaletteFlight {
    readonly start: number;
    readonly end: number;
    readonly curve: ReturnType<typeof SpringMotion.travel>;
    readonly clock: Animation;
}

// #endregion

/**
 * The overlay palette growing out of the sidebar's address field and
 * shrinking back into it, as the Mac's BrowserCommandSurfaceMorph paces it.
 * The card's frame and corners move from the field's to its own on the
 * sidebar's morph. Its glass takes over from the field as the frame leaves
 * it. Its contents keep their resting layout and show through the frame from
 * the top as it settles, fading in from a little under full size. Closing
 * runs the other way: the contents clear first, and the glass hands back to
 * the field as the frame lands on it. Where no field is on screen, the card
 * comes and goes where it rests; under Reduce Motion it does so at once.
 *
 * The glass and its blur travel together. The contents keep their resting
 * layout behind a clip that follows the frame.
 */
export class PaletteMorph {
    // #region Static Variables

    private static readonly context = Symbol();
    private static readonly contentScale = 0.97;
    private static readonly frameSamples = 40;

    // #endregion

    // #region Variables

    private readonly appearance: WindowAppearance;
    private readonly startPages = new Map<string, Element>();

    /** Whether the window's overlay is taking over Start Page blur. */
    public overlayPresent = $state(false);

    private source: HTMLElement | null = null;
    private sourceSpace: string | undefined;
    private flight: PaletteFlight | null = null;
    private readonly tracks: Animation[] = [];

    /** The size of the overlay's containing area. */
    public size = $state.raw({ width: 0, height: 0 });

    /** Where a top address field anchors a dropped palette. */
    public drop = $state.raw<{ left: number; top: number; width: number; radius: string; results: number } | null>(
        null,
    );

    // #endregion

    // #region Constructors

    /** Uses the window's motion settings and makes its handoff available to child fields. */
    public constructor(appearance: WindowAppearance) {
        this.appearance = appearance;
        setContext(PaletteMorph.context, this);
    }

    // #endregion

    // #region Actions - Measuring

    /** The morph of the containing window. */
    public static withinWindow(): PaletteMorph | undefined {
        return getContext(PaletteMorph.context);
    }

    /** Keeps the area and top address geometry current until the overlay unmounts. */
    public measure(area: HTMLDivElement): () => void {
        const field = this.pageAddressField();
        const measure = (): void => {
            if (field) {
                const box = field.getBoundingClientRect();
                const areaBox = area.getBoundingClientRect();
                const margin = spacing.small;
                const wanted = Math.max(box.width, PaletteListView.metrics.minimumInlineWidth);
                const rtl = field.matches(":dir(rtl)");
                const leading =
                    wanted >= innerWidth - margin * 2
                        ? margin
                        : Math.max(margin, rtl ? innerWidth - box.right : box.left);
                const width = Math.max(0, Math.min(wanted, innerWidth - leading - margin));
                this.drop = {
                    left: (rtl ? innerWidth - leading - width : leading) - areaBox.left,
                    top: box.top - areaBox.top,
                    width,
                    radius: getComputedStyle(field).borderTopLeftRadius,
                    results: Math.max(
                        0,
                        Math.min(
                            PaletteListView.metrics.maximumResultAreaHeight,
                            innerHeight - box.bottom - margin - PaletteListView.metrics.dividerHeight,
                        ),
                    ),
                };
            }
            this.size = { width: area.clientWidth, height: area.clientHeight };
        };
        measure();
        const observer = new ResizeObserver(measure);
        observer.observe(area);
        if (field) observer.observe(field);
        return () => {
            observer.disconnect();
            this.drop = null;
            this.size = { width: 0, height: 0 };
        };
    }

    // #endregion

    // #region Actions - Start Page

    /** Keeps the frame the tab grows from when its Start Page is replaced. */
    public rememberStartPage(tabId: string | null, element: Element): (() => void) | undefined {
        if (!tabId) return;
        this.startPages.set(tabId, element);
        return () => {
            if (this.startPages.get(tabId) === element) this.startPages.delete(tabId);
        };
    }

    /** Matches the Start Page's palette to that tab's new sidebar row. */
    public async promoteStartPage(tabId: string): Promise<void> {
        if (this.reducesMotion()) return;
        const from = this.startPages.get(tabId)?.getBoundingClientRect();
        if (!from?.width || !from.height) return;
        await tick();
        const identity = `[data-before-tab="${CSS.escape(tabId)}"]`;
        const row = this.visibleField(`.sidebar-slot:not(.collapsed) :is(.tab-row, .pinned-tile)${identity}`);
        if (!row) return;
        const to = row.getBoundingClientRect();
        const pace = Timed.of(tokens.contentNavigation);
        row.animate(
            [
                {
                    transform: `translate(${from.left - to.left}px, ${from.top - to.top}px) scale(${from.width / to.width}, ${from.height / to.height})`,
                    transformOrigin: "0 0",
                },
                { transform: "translate(0px, 0px) scale(1)", transformOrigin: "0 0" },
            ],
            { duration: pace.duration, easing: pace.css, composite: "add" },
        );
    }

    // #endregion

    // #region Actions - Motion

    private reducesMotion(): boolean {
        return matchMedia("(prefers-reduced-motion: reduce)").matches;
    }

    /** The visible field that hands its frame to the palette, including the focused card of a split. */
    private visibleField(selector: string): HTMLElement | null {
        const field = document.querySelector<HTMLElement>(selector);
        const box = field?.getBoundingClientRect();
        return field &&
            box &&
            box.width > 0 &&
            box.right > 0 &&
            box.left < innerWidth &&
            box.bottom > 0 &&
            box.top < innerHeight
            ? field
            : null;
    }

    /** Finds the shown split or top address field. */
    private pageAddressField(): HTMLElement | null {
        return (
            this.visibleField(
                ".space-content-page:not([inert]) .page-column.focused .split-address-toolbar .address-field",
            ) ?? this.visibleField(".page-address-toolbar:not(.split-address-toolbar):not([inert]) .address-field")
        );
    }

    private addressField(): HTMLElement | null {
        return (
            this.pageAddressField() ??
            this.visibleField(".sidebar-slot:not(.collapsed):not([inert]) .address-field") ??
            this.visibleField(".quick-address .address-field")
        );
    }

    /** Brings the overlay from its address field, or shows it in place when motion is off. */
    public openPalette(parts: PaletteParts, reversing: boolean): void {
        if (!reversing) {
            this.source = this.addressField();
            this.sourceSpace = this.source?.dataset.addressSpace;
        }
        this.move(parts, true, reversing);
    }

    /** Returns the overlay to the same field, keeping its current position and speed. */
    public closePalette(parts: PaletteParts): number {
        return this.move(parts, false, true);
    }

    /** Releases both the overlay and the address field when the layer unmounts. */
    public release(): void {
        this.cancel();
        this.source = null;
        this.sourceSpace = undefined;
    }

    private move(parts: PaletteParts, opening: boolean, reversing: boolean): number {
        const previous = reversing ? this.flight : null;
        const seconds = Number(previous?.clock.currentTime ?? 0) / 1000;
        const end = opening ? 1 : 0;
        const moving = previous ? seconds * 1000 < previous.curve.duration : opening;
        const start = previous ? (moving ? previous.start + previous.curve.position(seconds) : previous.end) : 1 - end;
        const velocity = previous && moving ? previous.curve.velocity(seconds) : 0;
        const field =
            this.source?.isConnected && this.source.dataset.addressSpace === this.sourceSpace ? this.source : null;
        const glassTransform = !field && previous ? getComputedStyle(parts.glass).transform : undefined;
        const revealTransform = glassTransform ? getComputedStyle(parts.reveal).transform : undefined;
        const revealClip = glassTransform ? getComputedStyle(parts.reveal).clipPath : undefined;
        const animations = !this.reducesMotion() && this.appearance.current.address.animatesIntoCommandPalette;
        const glassOpacity = reversing ? Number(getComputedStyle(parts.glass).opacity) : 0;
        const contentOpacity = reversing ? Number(getComputedStyle(parts.contents).opacity) : 0;
        const scrimOpacity = reversing ? Number(getComputedStyle(parts.scrim).opacity) : 0;
        const fieldOpacity = field ? Number(getComputedStyle(field).opacity) : 1;
        const contentTransform = reversing
            ? getComputedStyle(parts.contents).transform
            : `scale(${PaletteMorph.contentScale})`;
        this.cancel();
        parts.scrim.style.removeProperty("opacity");

        if (!animations || (!field && !previous)) {
            if (field && opening) this.track(field, [{ opacity: 0 }, { opacity: 0 }], 0, 0, "linear");
            return 0;
        }

        const fade = Timed.of(tokens.contentReveal);
        const trailing = tokens.sidebarMorph.visualDuration * 1000 - fade.duration;
        // An interrupted handoff starts its fades at their current opacities.
        const delayed = !reversing || !moving ? trailing : 0;
        const show = opening ? 1 : 0;
        const glassDelay = opening ? 0 : delayed;
        const contentDelay = opening ? delayed : 0;
        const curve = SpringMotion.travel(tokens.sidebarMorph, end - start, moving ? velocity : 0);
        const at = (fraction: number): number =>
            fraction === 1 ? end : start + curve.position((fraction * curve.duration) / 1000);

        const scrim = this.samples((fraction) => ({
            opacity: opening
                ? Math.max(scrimOpacity, Math.min(1, at(fraction)))
                : Math.min(scrimOpacity, Math.max(0, at(fraction))),
        }));
        const clock = this.track(parts.scrim, scrim, curve.duration, 0, "linear");
        this.flight = { start, end, curve, clock };

        if (field) this.frame(parts, field, at, curve.duration);
        if (glassTransform) {
            this.track(
                parts.glass,
                [{ transform: glassTransform }, { transform: glassTransform }],
                curve.duration,
                0,
                "linear",
            );
            const reveal = { transform: revealTransform, clipPath: revealClip };
            this.track(parts.reveal, [reveal, reveal], curve.duration, 0, "linear");
        }
        this.track(parts.glass, [{ opacity: glassOpacity }, { opacity: show }], fade.duration, glassDelay, fade.css);
        this.track(
            parts.contents,
            [
                { opacity: contentOpacity, transform: contentTransform },
                { opacity: show, transform: opening ? "scale(1)" : `scale(${PaletteMorph.contentScale})` },
            ],
            fade.duration,
            contentDelay,
            fade.css,
        );
        if (field) {
            this.track(field, [{ opacity: fieldOpacity }, { opacity: 1 - show }], fade.duration, glassDelay, fade.css);
        }
        return Math.max(curve.duration, glassDelay + fade.duration, contentDelay + fade.duration);
    }

    private frame(parts: PaletteParts, field: HTMLElement, at: (fraction: number) => number, duration: number): void {
        const card = parts.card.getBoundingClientRect();
        const gap = field.getBoundingClientRect();
        const fieldRadius = parseFloat(getComputedStyle(field).borderTopLeftRadius);
        const cardRadius = parseFloat(getComputedStyle(parts.card).borderTopLeftRadius);
        const glass: Keyframe[] = [];
        const reveal: Keyframe[] = [];
        for (let index = 0; index <= PaletteMorph.frameSamples; index++) {
            const progress = at(index / PaletteMorph.frameSamples);
            const remaining = 1 - progress;
            const width = Math.max(1, card.width + (gap.width - card.width) * remaining);
            const fieldHeight = gap.height * remaining;
            const dx = (gap.left - card.left) * remaining;
            const dy = (gap.top - card.top) * remaining;
            const xScale = width / card.width;
            const radius = Math.max(0, cardRadius + (fieldRadius - cardRadius) * remaining);
            const side = (card.width - width) / 2;
            glass.push({
                transform: `translate(${dx}px, ${dy}px) scaleX(${xScale})`,
                height: `calc(${progress * 100}% + ${fieldHeight}px)`,
                borderRadius: `${radius / xScale}px / ${radius}px`,
            });
            reveal.push({
                transform: `translate(${dx - side}px, ${dy}px)`,
                clipPath: `inset(0px ${side}px calc(${remaining * 100}% - ${fieldHeight}px) ${side}px round ${radius}px)`,
            });
        }
        const geometry = [
            this.track(parts.glass, glass, duration, 0, "linear"),
            this.track(parts.reveal, reveal, duration, 0, "linear"),
        ];
        if (at(1) === 1) {
            for (const track of geometry) {
                void track.finished.then(
                    () => track.cancel(),
                    () => undefined,
                );
            }
        }
    }

    private samples(draw: (fraction: number) => Keyframe): Keyframe[] {
        return Array.from({ length: PaletteMorph.frameSamples + 1 }, (_, index) =>
            draw(index / PaletteMorph.frameSamples),
        );
    }

    private track(
        element: HTMLElement,
        frames: Keyframe[],
        duration: number,
        delay: number,
        easing: string,
    ): Animation {
        const animation = element.animate(frames, { duration, delay, easing, fill: "both" });
        animation.startTime = document.timeline.currentTime;
        this.tracks.push(animation);
        return animation;
    }

    private cancel(): void {
        this.flight = null;
        for (const animation of this.tracks.splice(0)) animation.cancel();
    }

    // #endregion
}
