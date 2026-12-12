import type { BrandColor } from "@ohm/contracts";

// #region Types

/** A point on the color wheel, on a wheel of radius 1 centered on the origin, with y running down. */
export interface WheelPosition {
    readonly x: number;
    readonly y: number;
}

// #endregion

/**
 * A color as the color wheel reads it, line for line the Mac's
 * `OhmColorWheelPoint`: its hue, the angle round the wheel from red at the
 * top clockwise; its vibrancy, how far out from the gray center it sits,
 * vivid at the rim; and its lightness, which the wheel is drawn at and
 * Brightness sets. These are its HSL hue, saturation and lightness, so a
 * color read here comes back exactly. It also orbits a linked gradient's
 * colors with one that moves, as the Mac's `OhmColorStops.move` does. It
 * stays on the platform because the wheel's image is drawn from it, pixel by
 * pixel, and a handle wears the color under it.
 */
export class ColorWheelPoint {
    // #region Static Variables

    /**
     * How near black or white a set lightness comes, which looks black or
     * white but keeps the color's hue and vibrancy.
     */
    public static readonly edgeLightness = 0.004;

    /**
     * OhmColorStopsMetrics.vibrancyRoom: the vibrancy added to both sides of
     * a linked move's reach, so a moved color at the wheel's center still
     * carries the others in and out smoothly rather than multiplying their
     * distance by nothing.
     */
    private static readonly vibrancyRoom = 0.02;

    /** How far apart a color's channels must be for it to have a hue: closer, it reads as gray. */
    private static readonly graySpread = 1e-9;

    // #endregion

    // #region Variables

    /** The hue, from 0 to 1. */
    public readonly hue: number;
    /** How vivid the color is, from 0 for gray at the center to 1 at the rim. */
    public readonly vibrancy: number;
    /** The lightness, from 0 for black to 1 for white. */
    public readonly lightness: number;

    /** Where the color sits on a wheel of radius 1 centered on the origin, with y running down. */
    public get position(): WheelPosition {
        const angle = this.hue * 2 * Math.PI;
        return { x: Math.sin(angle) * this.vibrancy, y: -Math.cos(angle) * this.vibrancy };
    }

    /** The color itself. */
    public get color(): BrandColor {
        const chroma = (1 - Math.abs(2 * this.lightness - 1)) * this.vibrancy;
        const sector = this.hue * 6;
        const second = chroma * (1 - Math.abs((sector % 2) - 1));
        const match = this.lightness - chroma / 2;
        const [red, green, blue] = ColorWheelPoint.sectorChannels(Math.trunc(sector) % 6, chroma, second);
        return { red: red + match, green: green + match, blue: blue + match, alpha: 1 };
    }

    // #endregion

    // #region Constructors

    public constructor(hue: number, vibrancy: number, lightness: number) {
        const turned = hue % 1;
        this.hue = turned < 0 ? turned + 1 : turned;
        this.vibrancy = Math.min(Math.max(vibrancy, 0), 1);
        this.lightness = Math.min(Math.max(lightness, 0), 1);
    }

    // #endregion

    // #region Actions - Reading

    /**
     * The color at `position` on a wheel of radius 1 centered on the origin,
     * y running down, at `lightness`. A position past the rim takes the rim.
     */
    public static at(position: WheelPosition, lightness: number): ColorWheelPoint {
        const distance = Math.hypot(position.x, position.y);
        const angle = Math.atan2(position.x, -position.y);
        return new ColorWheelPoint(angle / (2 * Math.PI), distance, lightness);
    }

    /** `color` as the wheel reads it. */
    public static of(color: BrandColor): ColorWheelPoint {
        const high = Math.max(color.red, color.green, color.blue);
        const low = Math.min(color.red, color.green, color.blue);
        const lightness = (high + low) / 2;
        const spread = high - low;
        const hue = spread > ColorWheelPoint.graySpread ? ColorWheelPoint.hueOf(color, high, spread) / 6 : 0;
        const room = 1 - Math.abs(2 * lightness - 1);
        return new ColorWheelPoint(hue, room > 0 ? spread / room : 0, lightness);
    }

    /** The hue of a color whose brightest channel is `high`, in sixths of a turn. */
    private static hueOf(color: BrandColor, high: number, spread: number): number {
        if (high === color.red) return ((color.green - color.blue) / spread) % 6;
        return high === color.green ? (color.blue - color.red) / spread + 2 : (color.red - color.green) / spread + 4;
    }

    /** The red, green and blue before lightness of a color in `sector` of the wheel, each sixth one ramp. */
    private static sectorChannels(sector: number, chroma: number, second: number): readonly [number, number, number] {
        const ramps: readonly (readonly [number, number, number])[] = [
            [chroma, second, 0],
            [second, chroma, 0],
            [0, chroma, second],
            [0, second, chroma],
            [second, 0, chroma],
            [chroma, 0, second],
        ];
        return ramps[sector] ?? ramps[5];
    }

    // #endregion

    // #region Actions - Changing

    /** The color at this hue and vibrancy, at `lightness`. */
    public withLightness(lightness: number): ColorWheelPoint {
        return new ColorWheelPoint(this.hue, this.vibrancy, lightness);
    }

    /**
     * This color as a linked gradient carries it when another of its colors
     * moves from `from` to `to`, as the Mac's `OhmColorStops.move` orbits
     * the rest: turned round the wheel's center by the same angle, drawn in or
     * out in proportion, and lightened or darkened by the same step, never
     * past the rim.
     */
    public orbiting(from: ColorWheelPoint, to: ColorWheelPoint): ColorWheelPoint {
        const room = ColorWheelPoint.vibrancyRoom;
        const reach = (to.vibrancy + room) / (from.vibrancy + room);
        return new ColorWheelPoint(
            this.hue + to.hue - from.hue,
            (this.vibrancy + room) * reach - room,
            this.lightness + to.lightness - from.lightness,
        );
    }

    // #endregion
}
