import type { TransitionConfig } from "svelte/transition";

import { motion as tokens } from "@ohm/design";

import { Presence } from "../animation/Presence";
import { Timed } from "../animation/Timed";

/** The address and navigation glides of BrowserWindowChromeMorph. */
export class ChromeBarTransition {
    // #region Actions - Placement

    public static top(node: Element, sidebarOnRight: boolean): TransitionConfig {
        return ChromeBarTransition.glide(node, sidebarOnRight ? 32 : -32, 8);
    }

    public static sidebar(node: Element, sidebarOnRight: boolean): TransitionConfig {
        return ChromeBarTransition.glide(node, sidebarOnRight ? -28 : 28, -10);
    }

    private static glide(node: Element, x: number, y: number): TransitionConfig {
        if (Timed.reducesMotion()) return { duration: 0 };
        return Presence.transition(node, { pose: { x, y, opacity: 0 }, timing: tokens.chrome });
    }

    // #endregion
}
