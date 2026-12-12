/**
 * How tall the palette's results stand: the overlay's card holds them at a
 * height of its own, and a palette that grows with its results, embedded or
 * dropping back into the address field, lets them grow up to a limit.
 */
export class PaletteResultArea {
    // #region Variables

    /** The height the results stand at, as CSS, or nothing when they grow with their rows. */
    public readonly height: string | undefined;

    /** The most the results grow to, as CSS, or nothing when they stand at a height. */
    public readonly maxHeight: string | undefined;

    // #endregion

    // #region Constructors

    private constructor(height: number | null, maxHeight: number | null) {
        this.height = height === null ? undefined : `${height}px`;
        this.maxHeight = maxHeight === null ? undefined : `${maxHeight}px`;
    }

    // #endregion

    // #region Actions - Sizing

    /** Results that stand `height` pixels tall. */
    public static fixed(height: number): PaletteResultArea {
        return new PaletteResultArea(height, null);
    }

    /** Results that grow with their rows, up to `maxHeight` pixels. */
    public static growing(maxHeight: number): PaletteResultArea {
        return new PaletteResultArea(null, maxHeight);
    }

    // #endregion
}
