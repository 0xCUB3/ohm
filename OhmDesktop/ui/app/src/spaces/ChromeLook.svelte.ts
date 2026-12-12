import { untrack } from "svelte";

import type { SpaceState } from "@ohm/contracts";

import { ChromeLookColor } from "./ChromeLookColor";
import type { PagerFrame, SpacePager } from "./SpacePager";
import type { SpacePaints } from "./SpacePaints.svelte";

// #region Types

/** The window and the ordered Spaces it draws. */
export interface ChromeLookWindow {
    readonly element: HTMLElement | null | undefined;
    readonly spaces: readonly SpaceState[];
}

type Palette = ReadonlyMap<ChromeLookColor, readonly number[]>;

// #endregion

/** Blends the look of stationary chrome across a slide, as the Mac's SpaceBackdropBlend does. */
export class ChromeLook {
    // #region Static Variables

    private static readonly chrome =
        ".title-bar, .sidebar-slot .address-area, .sidebar-slot .space-strip-utilities, .sidebar-slot .space-picker-overflow, .sidebar-slot .sidebar-toolbar";

    // #endregion

    // #region Variables

    private readonly pager: SpacePager;
    private looks = new Map<string, boolean>();
    private element: HTMLElement | null = null;
    private palettes: { readonly dark: Palette; readonly light: Palette } | null = null;
    private applied: string | null = null;
    private stop: (() => void) | null = null;

    // #endregion

    // #region Constructors

    /** Follows the window's root and paint while the window is mounted. */
    public constructor(pager: SpacePager, window: ChromeLookWindow, paints: SpacePaints) {
        this.pager = pager;
        $effect(() => {
            const element = window.element;
            this.looks = new Map(window.spaces.map((space) => [space.id, paints.toneOf(space).readsLight]));
            untrack(() => this.follow(element));
        });
        $effect(() => () => this.detach());
    }

    // #endregion

    // #region Actions - Following

    private follow(element: HTMLElement | null | undefined): void {
        if (this.element && this.element !== element) this.detach();
        if (!element) return;
        if (!this.element) {
            this.element = element;
            this.palettes = { dark: this.readPalette(element, false), light: this.readPalette(element, true) };
            this.stop = this.pager.subscribeFrames((frame) => this.draw(frame));
        }
        this.draw(this.pager.frame, true);
    }

    private detach(): void {
        this.stop?.();
        this.stop = null;
        this.element = null;
        this.palettes = null;
        this.applied = null;
    }

    private draw(frame: PagerFrame, force = false): void {
        const element = this.element;
        const palettes = this.palettes;
        if (!element || !palettes) return;
        const fraction = this.lightness(frame);
        if (fraction === null) return;
        // Keep the chrome's CSS transitions from restarting and trailing every frame.
        const key = `${fraction.toFixed(3)}${frame.phase.isAtRest ? "" : " moving"}`;
        if (key === this.applied && !force) return;
        this.applied = key;
        const values = this.blend(palettes.dark, palettes.light, fraction);
        for (const target of element.querySelectorAll<HTMLElement>(ChromeLook.chrome)) {
            for (const [name, value] of values) target.style.setProperty(name, value);
            target.classList.toggle("look-following", !frame.phase.isAtRest);
        }
    }

    // #endregion

    // #region Actions - Colors

    private readPalette(root: HTMLElement, light: boolean): Palette {
        const probe = document.createElement("div");
        probe.className = `space-page ${light ? "reads-light" : "reads-dark"}`;
        probe.style.display = "none";
        root.append(probe);
        const style = getComputedStyle(probe);
        const palette = new Map<ChromeLookColor, readonly number[]>();
        for (const color of ChromeLookColor.all) {
            const numbers = (style.getPropertyValue(color.name).match(/-?\d*\.?\d+/g) ?? []).map(Number);
            if (numbers.length >= 3) palette.set(color, numbers.length === 3 ? [...numbers, 1] : numbers.slice(0, 4));
        }
        probe.remove();
        return palette;
    }

    private lightness(frame: PagerFrame): number | null {
        const at = (id: string | null | undefined): number | null =>
            id && this.looks.has(id) ? (this.looks.get(id) ? 1 : 0) : null;
        if (frame.phase.isAtRest) return at(frame.originId);
        const sample = this.pager.interpolate(frame.position, frame.order.length);
        if (!sample) return at(frame.originId);
        const lower = at(frame.order[sample.lower]);
        const upper = at(frame.order[sample.upper]);
        if (lower === null || upper === null) return at(frame.originId);
        return lower + (upper - lower) * sample.fraction;
    }

    private blend(dark: Palette, light: Palette, fraction: number): [string, string][] {
        const values: [string, string][] = [];
        for (const color of ChromeLookColor.all) {
            const from = dark.get(color);
            const to = light.get(color);
            if (!from || !to) continue;
            values.push([color.name, color.mix(from, to, fraction)]);
        }
        return values;
    }

    // #endregion
}
