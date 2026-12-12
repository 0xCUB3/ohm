import {
    type AngularDrawnFill,
    type DrawnFill,
    type DrawnFillVisitor,
    type DrawnStop,
    type LinearDrawnFill,
    type RadialDrawnFill,
    type SolidDrawnFill,
    visitDrawnFill,
} from "@ohm/contracts";

import { BrandColorStyle } from "../appearance/BrandColorStyle";

/**
 * A fill the core drew (`DrawnFill`) as a CSS background, through the core's
 * generated visitor, one method per case: its color, or a gradient through the
 * core's dense stops, which CSS, blending in sRGB, draws as the Mac's
 * perceptual gradient. CSS measures angles from the top where the fill
 * measures them from the right, so each turns a quarter. `SvgFillPaint` draws
 * the same fills in SVG.
 */
export class CssFillPaint implements DrawnFillVisitor<string> {
    // #region Static Variables

    /** How far CSS's angles stand from the fill's: CSS's 0° points up, the fill's to the right. */
    private static readonly quarterTurn = 90;

    // #endregion

    // #region Variables

    /** The background a box wears. */
    public readonly background: string;

    // #endregion

    // #region Constructors

    public constructor(fill: DrawnFill) {
        this.background = visitDrawnFill(fill, this);
    }

    // #endregion

    // #region Actions - Cases

    public solidDrawnFill(fill: SolidDrawnFill): string {
        return BrandColorStyle.css(fill.middle);
    }

    public linearDrawnFill(fill: LinearDrawnFill): string {
        return `linear-gradient(${fill.degrees + CssFillPaint.quarterTurn}deg, ${this.stops(fill.stops)})`;
    }

    public radialDrawnFill(fill: RadialDrawnFill): string {
        return `radial-gradient(closest-side, ${this.stops(fill.stops)})`;
    }

    public angularDrawnFill(fill: AngularDrawnFill): string {
        const wedges = fill.sweep.map(
            (color, wedge) => `${BrandColorStyle.css(color)} ${((wedge + 0.5) / fill.sweep.length) * 100}%`,
        );
        return `conic-gradient(from ${fill.degrees + CssFillPaint.quarterTurn}deg, ${wedges.join(", ")})`;
    }

    // #endregion

    // #region Actions - Stops

    /** The core's stops as a CSS gradient lists them, each at its whole percent along. */
    private stops(stops: readonly DrawnStop[]): string {
        return stops.map((stop) => `${BrandColorStyle.css(stop.color)} ${Math.round(stop.location * 100)}%`).join(", ");
    }

    // #endregion
}
