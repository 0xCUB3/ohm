import type { BrandColor } from "@ohm/contracts";

// #region Types

/** One sixth of the hue circle, named by the channel at the top of it and the two that rise and fall across it. */
interface HueSector {
    readonly top: number;
    readonly rising: number;
    readonly falling: number;
    readonly offset: number;
}

// #endregion

/**
 * The colour a Settings sidebar row's glyph wears, as the Mac's
 * sidebarGlyphColor: its page's brand colour lifted a little in Dark Mode,
 * and the bright ones, such as butter and sky, deepened in Light Mode so they
 * hold on cream, keeping the hue.
 */
export class SettingsGlyphTint {
    // #region Actions - Colors

    /** The CSS colour of a glyph of `color`, as it reads in Dark Mode when `dark`. */
    public static of(color: BrandColor, dark: boolean): string {
        const { red, green, blue } = color;
        const brightness = Math.max(red, green, blue);
        const delta = brightness - Math.min(red, green, blue);
        const hue = SettingsGlyphTint.hue(red, green, blue, brightness, delta);
        const saturation = brightness === 0 ? 0 : delta / brightness;
        const shown = dark ? Math.max(brightness, 0.8) : Math.min(brightness, 0.72);
        const muted = dark ? saturation : Math.min(1, saturation * 1.12);
        const [r, g, b] = SettingsGlyphTint.channels(hue, muted, shown);
        return `rgb(${Math.round(r * 255)} ${Math.round(g * 255)} ${Math.round(b * 255)})`;
    }

    /** The hue of red, green and blue, from 0 up to 1. */
    private static hue(red: number, green: number, blue: number, brightness: number, delta: number): number {
        if (delta <= 0) return 0;
        const sectors: readonly HueSector[] = [
            { top: red, rising: green, falling: blue, offset: 0 },
            { top: green, rising: blue, falling: red, offset: 2 },
            { top: blue, rising: red, falling: green, offset: 4 },
        ];
        // The brightness is one of the three channels, so one sector always has it at the top.
        const sector = sectors.find((candidate) => candidate.top === brightness) ?? sectors[0];
        const hue = ((sector.rising - sector.falling) / delta + sector.offset) / 6;
        return hue < 0 ? hue + 1 : hue;
    }

    /** Hue, saturation and brightness back to red, green and blue. */
    private static channels(hue: number, saturation: number, brightness: number): readonly number[] {
        const sector = Math.floor(hue * 6);
        const fraction = hue * 6 - sector;
        const lowest = brightness * (1 - saturation);
        const falling = brightness * (1 - fraction * saturation);
        const rising = brightness * (1 - (1 - fraction) * saturation);
        const sectors = [
            [brightness, rising, lowest],
            [falling, brightness, lowest],
            [lowest, brightness, rising],
            [lowest, falling, brightness],
            [rising, lowest, brightness],
            [brightness, lowest, falling],
        ];
        return sectors[sector % 6];
    }

    // #endregion
}
