import type { BrandColor } from "@ohm/contracts";

// #region Types

/** The color or texture a popover slider edits, with the track and thumb it wears. */
export interface ColorSliderValue {
    readonly title: string;
    readonly value: number;
    readonly track: readonly BrandColor[];
    readonly thumb: BrandColor;
    readonly showsGrain: boolean;
    change(value: number): void;
}

// #endregion
