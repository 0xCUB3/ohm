import type { TransitionConfig } from "svelte/transition";

import type { Spring } from "@ohm/design";

import type { Pose, Timing } from "../animation/MotionTypes";
import { Timed } from "../animation/Timed";

// #region Types

/** Options for transitioning between a pose and rest using Motion's default curves. */
export interface MotionDefaultsOptions {
    /** Where the element starts as it comes in, or ends as it goes; it rests fully opaque, unmoved and unscaled. */
    readonly pose: Pose;
    /** Whether it goes to the pose rather than coming from it. */
    readonly going?: boolean;
    /** Whether it comes or goes at once. */
    readonly instant?: boolean;
}

// #endregion

/**
 * Motion's default transitions, which a view falls back on where it names none:
 * opacity on a 0.3 s curve, a move on an underdamped spring (stiffness 500,
 * damping 25) and a scale on a firmer one (stiffness 550, damping 30), each
 * over its own time.
 */
export class DefaultMotion {
    // #region Static Variables

    /** Default opacity fade timing: 0.3 s on Motion's standard ease curve. */
    public static readonly fadeTiming: Timing = { duration: 0.3, ease: [0.25, 0.1, 0.35, 1] };

    private static readonly moveSpring = { stiffness: 500, damping: 25 } as const;
    private static readonly scaleSpring = { stiffness: 550, damping: 30 } as const;

    /** Shared default-motion curves reused across transitions. */
    public static readonly shared = new DefaultMotion();

    // #endregion

    // #region Variables

    private readonly fade: Timed;
    private readonly move: Timed;
    private readonly grow: Timed;

    // #endregion

    // #region Constructors

    /** Precomputes the timed curves for opacity, translation, and scale. */
    public constructor() {
        this.fade = Timed.of(DefaultMotion.fadeTiming);
        this.move = Timed.of(
            DefaultMotion.spring(DefaultMotion.moveSpring.stiffness, DefaultMotion.moveSpring.damping),
        );
        this.grow = Timed.of(
            DefaultMotion.spring(DefaultMotion.scaleSpring.stiffness, DefaultMotion.scaleSpring.damping),
        );
    }

    // #endregion

    // #region Actions - Transitions

    /**
     * Builds a Svelte transition between `pose` and rest on the default curve
     * for each property it changes. Under Reduce Motion it fades alone.
     */
    public static transition(node: Element, options: MotionDefaultsOptions): TransitionConfig {
        return DefaultMotion.shared.transition(node, options);
    }

    /** Builds the Svelte transition config using this instance's precomputed curves. */
    public transition(
        _node: Element,
        { pose, going = false, instant = false }: MotionDefaultsOptions,
    ): TransitionConfig {
        if (instant) return {};
        const reduced = Timed.reducesMotion();
        const fromOpacity = pose.opacity;
        const fromScale = pose.scale;
        const fades = fromOpacity !== undefined;
        const moves = !reduced && Boolean(pose.x || pose.y);
        const scales = !reduced && fromScale !== undefined;
        const duration = Math.max(
            fades ? this.fade.duration : 0,
            moves ? this.move.duration : 0,
            scales ? this.grow.duration : 0,
        );
        return {
            duration,
            css: (t: number): string => {
                // Svelte runs `t` with time, toward 1 coming in and toward 0 going.
                const elapsed = (going ? 1 - t : t) * duration;
                const along = (curve: Timed): number => curve.easing(Math.min(1, elapsed / curve.duration));
                const at = (from: number, rest: number, progress: number): number =>
                    going ? rest + (from - rest) * progress : from + (rest - from) * progress;
                const parts: string[] = [];
                if (fromOpacity !== undefined) parts.push(`opacity: ${at(fromOpacity, 1, along(this.fade))}`);
                const transforms: string[] = [];
                if (moves) {
                    const progress = along(this.move);
                    transforms.push(`translate(${at(pose.x ?? 0, 0, progress)}px, ${at(pose.y ?? 0, 0, progress)}px)`);
                }
                if (scales && fromScale !== undefined) transforms.push(`scale(${at(fromScale, 1, along(this.grow))})`);
                if (transforms.length) parts.push(`transform: ${transforms.join(" ")}`);
                return parts.join("; ");
            },
        };
    }

    private static spring(stiffness: number, damping: number): Spring {
        const omega = Math.sqrt(stiffness);
        return { type: "spring", visualDuration: (2 * Math.PI) / omega, bounce: 1 - damping / (2 * omega) };
    }

    // #endregion
}
