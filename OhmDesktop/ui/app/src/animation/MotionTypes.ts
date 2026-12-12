import type { Spring } from "@ohm/design";

// #region Types

/**
 * Ohm's motion in Svelte: the design tokens' springs and curves as
 * transitions for what comes and goes, and as timings for the animations the
 * compositor runs from keyframes or CSS transitions.
 *
 * A token is a spring, SwiftUI's duration and bounce, or a curve of a
 * duration in seconds, as `@ohm/design`'s `motion` names them.
 */
export type Timing =
    | (Spring & { readonly delay?: number })
    | { readonly duration: number; readonly ease?: Ease; readonly delay?: number };

/** A curve by name, as the tokens name them, or a cubic Bézier's control points. */
export type Ease = "linear" | "easeIn" | "easeOut" | "easeInOut" | readonly [number, number, number, number];

/**
 * Where something stands when it is not yet there or has gone, as Motion's
 * `initial` and `exit` named it. Lengths are pixels, angles degrees; what a
 * pose leaves out stays as the element rests.
 */
export interface Pose {
    readonly opacity?: number;
    readonly x?: number;
    readonly y?: number;
    readonly scale?: number;
    readonly scaleX?: number;
    readonly scaleY?: number;
    readonly rotate?: number;
    readonly blur?: number;
}

export interface PresenceOptions {
    /** Where the element starts as it comes in, or ends as it goes. */
    readonly pose: Pose;
    readonly timing: Timing;
    /**
     * Takes a going element out of the layout as it starts to go, so what
     * stays moves into its place at once, as Motion's `popLayout` did. Its
     * offset parent must be positioned.
     */
    readonly pop?: boolean;
    /** Where its scale grows from, as CSS's `transform-origin`. */
    readonly origin?: string;
    /** Holds the current transform while an interrupted entrance fades out. */
    readonly freezeTransform?: boolean;
    /** The pose when the person asked for less motion; by default the pose's opacity alone. */
    readonly reduced?: Pose;
}

// #endregion
