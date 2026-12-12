import type { PagerFrame, SettleTimeline } from "./SpacePager";

// #region Types

/** The style a leaf takes at a frame: what it animates on the compositor, and what it holds through a settle. */
export interface LeafStyle {
    readonly transform?: string;
    readonly opacity?: string;
    readonly hidden?: boolean;
    readonly zIndex?: string;
    readonly willChange?: string;
}

// #endregion

/** Writes the styles and manages the compositor animations of the window's pager leaves. */
export class PagerLeafMotion {
    // #region Static Variables

    /** The browser's play state for an animation that has been cancelled. */
    private static readonly cancelled: AnimationPlayState = "idle";

    // #endregion

    // #region Variables

    private readonly settleAnimations = new WeakMap<
        HTMLElement,
        { readonly id: number; readonly animation: Animation }
    >();
    private readonly heldSettles = new Map<number, Set<Animation>>();

    // #endregion

    // #region Actions - Drawing

    /** Starts the held animations of settle `id` on its clock, which started at `began`, and lets go of any older settle's. */
    public startHeldSettle(id: number, began: number): void {
        for (const animation of this.heldSettles.get(id) ?? []) {
            if (animation.playState !== PagerLeafMotion.cancelled) animation.startTime = began;
        }
        this.heldSettles.clear();
    }

    /** Writes `style` to `element`, touching only what changed, since even an unchanged write costs a style recalculation. */
    public apply(element: HTMLElement, style: LeafStyle): void {
        const target = element.style;
        const transform = style.transform ?? "";
        if (target.transform !== transform) target.transform = transform;
        const opacity = style.opacity ?? "";
        if (target.opacity !== opacity) target.opacity = opacity;
        const visibility = style.hidden ? "hidden" : "";
        if (target.visibility !== visibility) target.visibility = visibility;
        const zIndex = style.zIndex ?? "";
        if (target.zIndex !== zIndex) target.zIndex = zIndex;
        const willChange = style.willChange ?? "";
        if (target.willChange !== willChange) target.willChange = willChange;
    }

    /**
     * Runs `element`'s part in a settle as a compositor animation: its transform
     * and opacity sampled along the settle at the display's rate, from where the
     * settle is now. Moving a page from script each frame repaints what it holds,
     * its shadows and filters among them, which an integrated GPU can't keep up
     * with on a large window; an animation the compositor runs repaints nothing.
     * What doesn't animate (visibility, stacking) holds its value from the start.
     * Until the settle's clock starts, the animation holds at its first step.
     */
    public animate(element: HTMLElement, settle: SettleTimeline, style: (frame: PagerFrame) => LeafStyle): void {
        const running = this.settleAnimations.get(element);
        if (running?.id === settle.id) return;
        running?.animation.cancel();
        const samples = settle.samples.map((sample) => style(sample.frame));
        const began = settle.began;
        const now = samples[0];
        // Only what changes along the settle animates: an opacity held at 1 would
        // still have Chromium draw the element offscreen first.
        const moves = samples.some((sample) => sample.transform && sample.transform !== samples[0].transform);
        const fades = samples.some((sample) => (sample.opacity ?? "") !== (samples[0].opacity ?? ""));
        // Visibility and stacking hold through the settle: the pages it moves show, the area's clip hides what passes its edge.
        this.apply(element, {
            ...now,
            hidden: samples.every((sample) => sample.hidden),
            transform: moves ? element.style.transform : now.transform,
            opacity: fades ? element.style.opacity : now.opacity,
            willChange: [
                ...new Set([
                    ...(now.willChange ?? "").split(",").map((part) => part.trim()),
                    moves && "transform",
                    fades && "opacity",
                ]),
            ]
                .filter(Boolean)
                .join(", "),
        });
        if (!moves && !fades) {
            this.settleAnimations.set(element, { id: settle.id, animation: new Animation() });
            return;
        }
        // A page that wraps around the strip's ends jumps there, rather than sweeping across the area between two samples.
        const shift = (sample: LeafStyle): number =>
            Number(/translateX\((-?[\d.e+-]+)%\)/.exec(sample.transform ?? "")?.[1] ?? 0);
        const wraps = (index: number): boolean =>
            moves && index + 1 < samples.length && Math.abs(shift(samples[index + 1]) - shift(samples[index])) > 100;
        const keyframes = samples.map((sample, index) => ({
            offset: settle.samples[index].offset,
            ...(moves ? { transform: sample.transform || "translateX(0%)" } : {}),
            ...(fades ? { opacity: sample.opacity || "1" } : {}),
            ...(wraps(index) ? { easing: "step-end" } : {}),
        }));
        const animation = element.animate(keyframes, {
            duration: settle.duration * 1000,
            easing: "linear",
            fill: "forwards",
        });
        if (began === null) {
            // Held at the start with every other leaf until the settle's clock starts.
            animation.pause();
            animation.currentTime = 0;
            const held = this.heldSettles.get(settle.id) ?? new Set<Animation>();
            held.add(animation);
            this.heldSettles.set(settle.id, held);
        } else {
            // On the settle's own clock, so every leaf, whenever it came, stands at the same moment of it.
            animation.startTime = began;
        }
        this.settleAnimations.set(element, { id: settle.id, animation });
    }

    /** Ends `element`'s settle animation, if it runs one, leaving its own style to show. */
    public stop(element: HTMLElement): void {
        const running = this.settleAnimations.get(element);
        if (!running) return;
        running.animation.cancel();
        this.settleAnimations.delete(element);
    }

    // #endregion
}
