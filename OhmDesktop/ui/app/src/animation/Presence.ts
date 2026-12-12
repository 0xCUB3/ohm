import type { TransitionConfig } from "svelte/transition";

import type { PresenceOptions } from "./MotionTypes";
import { PoseStyle } from "./PoseStyle";
import { RestingStyle } from "./RestingStyle";
import { Timed } from "./Timed";

/**
 * Something coming or going, as Motion's `AnimatePresence` drew it: a Svelte
 * transition between a pose and where the element rests, for `in:Presence.transition`
 * and `out:Presence.transition`. It comes in from the pose and goes out to it, on the
 * token's spring or curve, run by the compositor.
 */
export class Presence {
    // #region Variables

    private readonly element: HTMLElement;
    private readonly options: PresenceOptions;

    // #endregion

    // #region Constructors

    private constructor(element: HTMLElement, options: PresenceOptions) {
        this.element = element;
        this.options = options;
    }

    // #endregion

    // #region Actions - Transitions

    /** The transition of `node` that `options` describe, as Svelte asks for one when the node comes or goes. */
    public static transition(node: Element, options: PresenceOptions): TransitionConfig {
        return new Presence(node as HTMLElement, options).config();
    }

    /** A reversible, fully opaque surface. The inert fallback covers a reversal before the first keyframe. */
    public static surface(node: Element, options: PresenceOptions): TransitionConfig {
        node.setAttribute("data-presence-surface", "");
        return new Presence(node as HTMLElement, options).config(1);
    }

    /** The transition, read from where the element stands now, and lifted out of the layout first when it pops. */
    private config(restingOpacity?: number): TransitionConfig {
        const { element, options } = this;
        const pose = Timed.reducesMotion() ? (options.reduced ?? { opacity: options.pose.opacity }) : options.pose;
        const { duration, delay, easing } = Timed.of(options.timing);
        const resting = new RestingStyle(element);
        if (options.pop && element.isConnected && !resting.isOutOfFlow) this.pop();
        const drawn = new PoseStyle(pose, restingOpacity ?? resting.opacity, resting.transform);
        const frozen = options.freezeTransform ? `; transform: ${resting.transform || "none"}` : "";
        if (options.origin) element.style.transformOrigin = options.origin;
        return {
            duration,
            delay,
            easing,
            css: (t) => drawn.at(t) + frozen,
        };
    }

    /**
     * Lifts the going element out of the layout where it stands, placed from
     * where it is drawn against its offset parent, so a list scrolled between
     * the two keeps it in place.
     */
    private pop(): void {
        const element = this.element;
        const { offsetWidth, offsetHeight } = element;
        const parent = element.offsetParent as HTMLElement | null;
        const box = element.getBoundingClientRect();
        const origin = parent?.getBoundingClientRect();
        const left = parent && origin ? box.left - origin.left - parent.clientLeft + parent.scrollLeft : box.left;
        const top = parent && origin ? box.top - origin.top - parent.clientTop + parent.scrollTop : box.top;
        Object.assign(element.style, {
            position: "absolute",
            left: `${left}px`,
            top: `${top}px`,
            width: `${offsetWidth}px`,
            height: `${offsetHeight}px`,
            margin: "0",
            pointerEvents: "none",
        });
    }

    // #endregion
}
