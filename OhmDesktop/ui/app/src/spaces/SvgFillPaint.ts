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
import AngularFillDefinition from "./AngularFillDefinition.svelte";
import { FillDefinitionView } from "./FillDefinitionView";
import LinearFillDefinition from "./LinearFillDefinition.svelte";
import RadialFillDefinition from "./RadialFillDefinition.svelte";

// #region Types

/** A box a fill spans, in the drawing's own units. */
export interface FillBox {
    readonly x: number;
    readonly y: number;
    readonly width: number;
    readonly height: number;
}

/** A gradient stop as SVG draws it: where along the gradient it stands, and its color. */
export interface PaintStop {
    readonly offset: number;
    readonly color: string;
}

/** A point in the drawing's own units. */
interface FillPoint {
    readonly x: number;
    readonly y: number;
}

/** A linear gradient between two points, through its stops. */
export interface LinearFillGeometry {
    readonly id: string;
    readonly x1: number;
    readonly y1: number;
    readonly x2: number;
    readonly y2: number;
    readonly stops: readonly PaintStop[];
}

/** A radial gradient from the middle out to the box's edges, stretched to the box. */
export interface RadialFillGeometry {
    readonly id: string;
    readonly cx: number;
    readonly cy: number;
    readonly r: number;
    readonly transform: string;
    readonly stops: readonly PaintStop[];
}

/** One wedge of an angular fill: its triangle out from the middle and its color. */
export interface FillWedge {
    readonly points: string;
    readonly fill: string;
}

/** An angular fill as wedges turning round the middle of its box. */
export interface AngularFillGeometry {
    readonly id: string;
    readonly box: FillBox;
    readonly wedges: readonly FillWedge[];
}

// #endregion

/**
 * A fill the core drew (`DrawnFill`) as an SVG paint over a box: its color, or
 * a gradient the definition names by `id`, through the core's generated
 * visitor, one method per case. The core gives each gradient stops dense
 * enough for SVG, which blends in sRGB, to draw the Mac's perceptual gradient,
 * and an angular fill's colors already sampled wedge by wedge; this object
 * only lays them out over the box. A linear fill runs between the box's edges
 * along its angle as SwiftUI's unit points do, a radial one rings out from the
 * middle to the box's edges, and an angular one turns round the middle from
 * its angle back to its first color. The Mac's SwiftUI `ShapeStyle` of a fill.
 */
export class SvgFillPaint implements DrawnFillVisitor<FillDefinitionView | null> {
    // #region Static Variables

    /** How far past its own share of the turn each wedge reaches, so no seam shows between neighbors. */
    private static readonly wedgeOverlap = 1.02;

    // #endregion

    // #region Variables

    /** The paint a shape wears: the fill's one color, or the gradient its definition names. */
    public readonly paint: string;
    /** The definition the paint names, drawn inside an SVG's `<defs>`, or null for one color. */
    public readonly definition: FillDefinitionView | null;
    private readonly id: string;
    private readonly box: FillBox;

    // #endregion

    // #region Constructors

    public constructor(fill: DrawnFill, id: string, box: FillBox) {
        this.id = id;
        this.box = box;
        this.definition = visitDrawnFill(fill, this);
        this.paint = this.definition?.paint ?? BrandColorStyle.css(fill.middle);
    }

    // #endregion

    // #region Actions - Cases

    public solidDrawnFill(_fill: SolidDrawnFill): FillDefinitionView | null {
        return null;
    }

    public linearDrawnFill(fill: LinearDrawnFill): FillDefinitionView | null {
        const radians = (fill.degrees * Math.PI) / 180;
        const end = this.at(0.5 + 0.5 * Math.cos(radians), 0.5 + 0.5 * Math.sin(radians));
        const start = this.at(0.5 - 0.5 * Math.cos(radians), 0.5 - 0.5 * Math.sin(radians));
        return FillDefinitionView.of(this.id, LinearFillDefinition, {
            definition: {
                id: this.id,
                x1: start.x,
                y1: start.y,
                x2: end.x,
                y2: end.y,
                stops: this.stops(fill.stops),
            },
        });
    }

    public radialDrawnFill(fill: RadialDrawnFill): FillDefinitionView | null {
        const center = this.at(0.5, 0.5);
        const squash = this.box.height / Math.max(1, this.box.width);
        return FillDefinitionView.of(this.id, RadialFillDefinition, {
            definition: {
                id: this.id,
                cx: center.x,
                cy: center.y,
                r: this.box.width / 2,
                stops: this.stops(fill.stops),
                transform: `translate(${center.x} ${center.y}) scale(1 ${squash}) translate(${-center.x} ${-center.y})`,
            },
        });
    }

    public angularDrawnFill(fill: AngularDrawnFill): FillDefinitionView | null {
        const count = fill.sweep.length;
        const center = this.at(0.5, 0.5);
        const reach = Math.hypot(this.box.width, this.box.height);
        const wedges = fill.sweep.map((color, wedge) => {
            const from = ((fill.degrees + (wedge / count) * 360) * Math.PI) / 180;
            const to = ((fill.degrees + ((wedge + SvgFillPaint.wedgeOverlap) / count) * 360) * Math.PI) / 180;
            return {
                points: `${center.x},${center.y} ${this.rim(center, reach, from)} ${this.rim(center, reach, to)}`,
                fill: BrandColorStyle.css(color),
            };
        });
        return FillDefinitionView.of(this.id, AngularFillDefinition, {
            definition: { id: this.id, box: this.box, wedges },
        });
    }

    // #endregion

    // #region Actions - Geometry

    /** The point `u` across and `v` down the box, each a fraction of it. */
    private at(u: number, v: number): FillPoint {
        return { x: this.box.x + u * this.box.width, y: this.box.y + v * this.box.height };
    }

    /** The point `reach` out from `center` at `angle` radians, as an SVG point. */
    private rim(center: FillPoint, reach: number, angle: number): string {
        return `${center.x + Math.cos(angle) * reach},${center.y + Math.sin(angle) * reach}`;
    }

    /** The core's stops as SVG draws them. */
    private stops(stops: readonly DrawnStop[]): PaintStop[] {
        return stops.map((stop) => ({ offset: stop.location, color: BrandColorStyle.css(stop.color) }));
    }

    // #endregion
}
