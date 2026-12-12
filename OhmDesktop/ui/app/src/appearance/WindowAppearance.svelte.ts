import { createSubscriber, MediaQuery } from "svelte/reactivity";

import { AppearanceNumber, type BrandColor, type DeviceAppearance, DeviceAppearanceStatics } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

/**
 * This device's appearance as the core publishes it, combined with the
 * browser's system color scheme and the desktop's sidebar motion scale, as the
 * Mac reads `BrowserDeviceAppearanceStore`. It changes nothing itself; every
 * edit sends a core intent through the session.
 */
export class WindowAppearance {
    // #region Static Variables

    private static readonly hexPattern = /^#[0-9a-f]{6}$/i;

    // #endregion

    // #region Variables

    private readonly core: OhmKernel;
    private readonly systemDark = new MediaQuery("(prefers-color-scheme: dark)");
    private readonly track: () => void;

    /** The core's published appearance, or the generated standard values before the first arrives. */
    public get current(): DeviceAppearance {
        this.track();
        return this.core.state.appearance ?? DeviceAppearanceStatics.default;
    }

    /** Whether this window draws dark now: the mode's own choice, or the system's when following the system. */
    public readonly readsDark = $derived(
        this.current.mode.followsSystem ? this.systemDark.current : this.current.mode.drawsDark,
    );

    /** How far Space colors dim toward charcoal right now: the chosen fraction while dark, otherwise zero. */
    public readonly darkSpaceDimming = $derived(this.readsDark ? this.current.darkSpaceDimming : 0);

    /**
     * How each desktop sidebar spring scales against `@ohm/design`'s
     * default-length springs, which already bake in the 160 ms standard; zero snaps.
     */
    public readonly sidebarMotionFactor = $derived(
        this.current.sidebarSlideLength / AppearanceNumber.sidebarSlideLength.standard,
    );

    /** The custom chrome accent color, or null when following each Space's accent. */
    public readonly customAccent = $derived(this.current.tabs.color ?? this.current.address.color);

    // #endregion

    // #region Constructors

    public constructor(core: OhmKernel) {
        this.core = core;
        this.track = createSubscriber((update) => {
            let shown = this.core.state.appearance;
            return this.core.state.subscribe(() => {
                if (this.core.state.appearance === shown) return;
                shown = this.core.state.appearance;
                update();
            });
        });
    }

    // #endregion

    // #region Actions - Colors

    /** Formats `color` as a six-digit `#rrggbb` hex string for a native color input. */
    public static hexColor(color: BrandColor): string {
        const channel = (value: number): string =>
            Math.round(Math.min(1, Math.max(0, value)) * 255)
                .toString(16)
                .padStart(2, "0");
        return `#${channel(color.red)}${channel(color.green)}${channel(color.blue)}`;
    }

    /** Parses a `#rrggbb` hex string into an opaque `BrandColor`, or null when invalid. */
    public static parseHexColor(text: string): BrandColor | null {
        if (!WindowAppearance.hexPattern.test(text)) return null;
        return {
            red: Number.parseInt(text.slice(1, 3), 16) / 255,
            green: Number.parseInt(text.slice(3, 5), 16) / 255,
            blue: Number.parseInt(text.slice(5, 7), 16) / 255,
            alpha: 1,
        };
    }

    // #endregion
}
