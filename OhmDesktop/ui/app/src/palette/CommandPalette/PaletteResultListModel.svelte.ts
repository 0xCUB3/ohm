import { untrack } from "svelte";
import type { AnimationConfig } from "svelte/animate";
import { flip } from "svelte/animate";
import type { TransitionConfig } from "svelte/transition";

import { motion } from "@ohm/design";

import { Presence } from "../../animation/Presence";
import { Timed } from "../../animation/Timed";
import type { PaletteInteraction } from "../PaletteInteraction.svelte";
import type { PaletteListView } from "./PaletteListView";

// #region Types

/** What the result list follows: the palette whose keyboard moves the selection, and the list that scrolls to it. */
export interface PaletteResultListSource {
    readonly model: PaletteInteraction;
    readonly list: PaletteListView;
}

// #endregion

/**
 * The palette's results as they scroll: each time the keyboard moves the
 * selection, the list scrolls the selected row into view. Make it during the
 * result list's initialization.
 */
export class PaletteResultListModel {
    // #region Variables

    /** The element the results scroll in. */
    public element: HTMLDivElement | undefined;

    public contents: HTMLDivElement | undefined = $state();
    public height: string | undefined = $state();

    // #endregion

    // #region Constructors

    /** Scrolls `source.list` as `source.model`'s keyboard moves. */
    public constructor(source: PaletteResultListSource) {
        this.element = $state();
        $effect(() => {
            void source.model.keyboardRevision;
            void source.model.rows;
            const native = this.element;
            untrack(() => source.list.scroll(native));
        });
        $effect(() => {
            const contents = this.contents;
            if (!contents) return;
            const resize = (): void => {
                this.height = `${contents.offsetHeight}px`;
            };
            const observer = new ResizeObserver(resize);
            resize();
            observer.observe(contents);
            return () => observer.disconnect();
        });
    }

    // #endregion

    // #region Actions - Motion

    public static move(element: Element, positions: { from: DOMRect; to: DOMRect }): AnimationConfig {
        const timing = Timed.of(motion.collection);
        return flip(element, positions, {
            duration: Timed.reducesMotion() ? 0 : timing.duration,
            easing: timing.easing,
        });
    }

    public static enter(element: Element): TransitionConfig {
        const row = element as HTMLElement;
        row.removeAttribute("inert");
        for (const property of ["position", "left", "top", "width", "height", "margin", "pointer-events"])
            row.style.removeProperty(property);
        if (Timed.reducesMotion()) return { duration: 0 };
        return Presence.transition(element, { pose: { opacity: 0 }, timing: motion.collection });
    }

    public static leave(element: Element): TransitionConfig {
        if (Timed.reducesMotion()) return { duration: 0 };
        element.setAttribute("inert", "");
        return Presence.transition(element, { pose: { opacity: 0 }, timing: motion.collection, pop: true });
    }

    // #endregion
}
