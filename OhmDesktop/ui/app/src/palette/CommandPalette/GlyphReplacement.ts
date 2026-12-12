import type { TransitionConfig } from "svelte/transition";

import { motion } from "@ohm/design";

import { Timed } from "../../animation/Timed";

/** The soft replacement of a symbol or trailing label, as in the Mac palette and address field. */
export class GlyphReplacement {
    // #region Actions - Transition

    public static show(_element: Element): TransitionConfig {
        const timing = Timed.of(motion.contentState);
        return {
            duration: Timed.reducesMotion() ? 0 : timing.duration,
            easing: timing.easing,
            css: (shown) => `opacity: ${shown}; filter: blur(${(1 - shown) * 4}px)`,
        };
    }

    public static label(_element: Element): TransitionConfig {
        const timing = Timed.of(motion.paletteOpening);
        return {
            duration: timing.duration,
            easing: timing.easing,
            css: (shown) => `opacity: ${shown}; filter: blur(${(1 - shown) * 4}px)`,
        };
    }

    public static control(_element: Element): TransitionConfig {
        const timing = Timed.of(motion.controlState);
        return {
            duration: Timed.reducesMotion() ? 0 : timing.duration,
            easing: timing.easing,
            css: (shown) => `opacity: ${shown}`,
        };
    }

    // #endregion
}
