import { prefersReducedMotion } from "svelte/motion";

import { SpringMotion } from "@ohm/design";

import { MotionCurve } from "./MotionCurve";
import type { Timing } from "./MotionTypes";

/**
 * A motion token resolved for Svelte and for the compositor: how long it
 * takes and waits, how far along it stands at a fraction of its time, and
 * the same easing as CSS. A spring is SwiftUI's spring of its duration and
 * bounce, which `@ohm/design` draws; a curve is the cubic Bézier it names.
 */
export class Timed {
    // #region Variables

    /** How long it takes, in milliseconds. */
    public readonly duration: number;

    /** How long it waits before it starts, in milliseconds. */
    public readonly delay: number;

    /** How far along it stands at a fraction of its time, for Svelte's transitions and tweens. */
    public readonly easing: (t: number) => number;

    /** The same easing as CSS, for `element.animate` and CSS transitions. */
    public readonly css: string;

    // #endregion

    // #region Constructors

    private constructor(duration: number, delay: number, easing: (t: number) => number, css: string) {
        this.duration = duration;
        this.delay = delay;
        this.easing = easing;
        this.css = css;
    }

    // #endregion

    // #region Actions - Resolving

    /** A token's duration, delay and easing in the forms Svelte and the compositor take. */
    public static of(timing: Timing): Timed {
        const delay = Math.round((timing.delay ?? 0) * 1000);
        // A design token is a spring, which says so, or a curve; it is read once here.
        if ("type" in timing) {
            const { position, duration } = SpringMotion.curve(timing);
            const seconds = duration / 1000;
            return new Timed(
                Math.round(duration),
                delay,
                (t) => (t >= 1 ? 1 : position(t * seconds)),
                SpringMotion.easing(timing).easing,
            );
        }
        const curve = MotionCurve.of(timing.ease);
        return new Timed(Math.round(timing.duration * 1000), delay, curve.easing, curve.css);
    }

    /** Whether the person asked the system for less motion, followed by the expression that reads it. */
    public static reducesMotion(): boolean {
        return prefersReducedMotion.current;
    }

    /** A token as a CSS transition's duration, delay and easing, for `transition` on the property it moves. */
    public static transitionStyle(property: string, timing: Timing): string {
        return Timed.of(timing).transition(property);
    }

    /** This timing as a CSS transition of `property`, which takes no time when the person asked for less motion. */
    public transition(property: string): string {
        return `${property} ${Timed.reducesMotion() ? 0 : this.duration}ms ${this.css} ${this.delay}ms`;
    }

    // #endregion
}
