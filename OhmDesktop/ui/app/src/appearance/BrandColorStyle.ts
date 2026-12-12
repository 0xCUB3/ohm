import type { BrandColor } from "@ohm/contracts";

/**
 * A brand color as CSS draws it, as the Mac's `BrandColor.color` does: its
 * channels clamped to what a screen shows, and its alpha at the opacity a
 * view asks for. It answers without making anything, since a color wheel's
 * handle asks for one each time the pointer moves.
 */
export class BrandColorStyle {
    // #region Static Variables

    /** BrandColor.indigo, the Mac's color for a palette with none. */
    public static readonly indigo: BrandColor = { red: 88 / 255, green: 86 / 255, blue: 214 / 255, alpha: 1 };

    // #endregion

    // #region Constructors

    private constructor() {}

    // #endregion

    // #region Actions - Styling

    /** `color` as CSS, at `opacity` times its own alpha. */
    public static css(color: BrandColor, opacity = 1): string {
        const { channel } = BrandColorStyle;
        return `rgb(${channel(color.red)} ${channel(color.green)} ${channel(color.blue)} / ${color.alpha * opacity})`;
    }

    /** A channel's share as the 0 to 255 CSS takes. */
    private static channel(value: number): number {
        return Math.round(Math.min(1, Math.max(0, value)) * 255);
    }

    // #endregion
}
