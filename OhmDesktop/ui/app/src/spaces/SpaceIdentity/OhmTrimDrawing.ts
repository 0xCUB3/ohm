import { type OhmBackplate, OhmTrim, type OhmTrimVisitor, visitOhmTrim } from "@ohm/contracts";

import { OhmPlatePath } from "./OhmPlatePath";
import { UnitPath } from "./UnitPath";
import type { PathShape, Rect } from "./UnitPathCommand";

// #region Types

/** One elliptical leaf along a laurel branch. */
export interface LaurelLeaf {
    readonly cx: number;
    readonly cy: number;
    readonly rx: number;
    readonly ry: number;
    readonly transform: string;
}

/** One side of the laurel wreath: its curved stem and the leaves along it. */
export interface LaurelBranch {
    readonly fill: string;
    readonly stem: PathShape;
    readonly leaves: readonly LaurelLeaf[];
}

/** One circular bead in a beaded border. */
export interface TrimBead {
    readonly cx: number;
    readonly cy: number;
    readonly r: number;
}

/** A ring of circular beads framing the ohm. */
export interface BeadRing {
    readonly fill: string;
    readonly beads: readonly TrimBead[];
}

/** The typed geometric pieces of a ohm's border, drawn without kind switches. */
export interface OhmTrimPieces {
    readonly paths: readonly PathShape[];
    readonly laurel: readonly LaurelBranch[];
    readonly beads: readonly BeadRing[];
}

// #endregion

/**
 * The border framing a ohm's plate, as the Mac's `BrowserSpaceOhmTrimView`.
 * Plate-following borders read their ring scales and weights from the core's
 * `OhmTrim.rings`; procedural borders (seal, laurel, sunburst, beaded) compute
 * from the core's measures through the generated visitor.
 */
export class OhmTrimDrawing implements OhmTrimVisitor<OhmTrimPieces> {
    // #region Static Variables

    private static readonly emptyPaths: readonly PathShape[] = [];
    private static readonly emptyLaurel: readonly LaurelBranch[] = [];
    private static readonly emptyBeads: readonly BeadRing[] = [];

    /** Empty border pieces shared by trims that draw nothing. */
    private static readonly empty: OhmTrimPieces = {
        paths: OhmTrimDrawing.emptyPaths,
        laurel: OhmTrimDrawing.emptyLaurel,
        beads: OhmTrimDrawing.emptyBeads,
    };

    /**
     * Scallop count used when stroking a seal backplate in a plate-following trim.
     * Matches Windows' existing drawing (note: Mac uses `ohm.sealTeeth` instead).
     */
    private static readonly trimSealScallops = 14;

    // #endregion

    // #region Variables

    private readonly weight: number;
    private readonly detail: number;
    private readonly backplate: OhmBackplate;
    private readonly plate: Rect;
    private readonly color: string;
    private readonly size: number;
    private readonly lineWidth: number;

    // #endregion

    // #region Constructors

    public constructor(
        weight: number,
        detail: number,
        backplate: OhmBackplate,
        plate: Rect,
        color: string,
        size: number,
    ) {
        this.weight = weight;
        this.detail = detail;
        this.backplate = backplate;
        this.plate = plate;
        this.color = color;
        this.size = size;
        this.lineWidth = Math.max(OhmTrim.minimumLineWidth, size * OhmTrim.lineWidthFraction * weight);
    }

    // #endregion

    // #region Actions - Borders

    /** The border pieces for `trim`. */
    public of(trim: OhmTrim): OhmTrimPieces {
        return visitOhmTrim(trim, this);
    }

    public none(): OhmTrimPieces {
        return OhmTrimDrawing.empty;
    }

    public shield(): OhmTrimPieces {
        return this.plateRings(OhmTrim.shield);
    }

    public line(): OhmTrimPieces {
        return this.plateRings(OhmTrim.line);
    }

    public doubleLine(): OhmTrimPieces {
        return this.plateRings(OhmTrim.doubleLine);
    }

    public doubleRing(): OhmTrimPieces {
        return this.plateRings(OhmTrim.doubleRing);
    }

    public seal(): OhmTrimPieces {
        const d = OhmPlatePath.scalloped(
            this.scaledPlate(OhmTrim.sealScale),
            Math.max(OhmTrim.minimumSealDetail, this.detail),
        );
        return {
            paths: [
                {
                    d,
                    fill: "none",
                    stroke: this.color,
                    strokeWidth: this.lineWidth * OhmTrim.sealWeightMultiplier,
                },
            ],
            laurel: OhmTrimDrawing.emptyLaurel,
            beads: OhmTrimDrawing.emptyBeads,
        };
    }

    public laurel(): OhmTrimPieces {
        return {
            paths: OhmTrimDrawing.emptyPaths,
            laurel: [this.laurelBranch(-1), this.laurelBranch(1)],
            beads: OhmTrimDrawing.emptyBeads,
        };
    }

    public sunburst(): OhmTrimPieces {
        const rays = Math.max(OhmTrim.minimumDetail, this.detail);
        const step = (2 * Math.PI) / rays;
        const spread =
            (step * Math.min(OhmTrim.sunburstMaxSpread, OhmTrim.sunburstThicknessFraction * this.weight)) / 2;
        const center = this.size / 2;
        let d = "";
        for (let index = 0; index < rays; index++) {
            const angle = index * step - Math.PI / 2;
            d += `M${this.rayPoint(center, angle - spread, OhmTrim.sunburstInnerRadius)}L${this.rayPoint(center, angle, OhmTrim.sunburstOuterRadius)}L${this.rayPoint(center, angle + spread, OhmTrim.sunburstInnerRadius)}Z`;
        }
        return {
            paths: [{ d, fill: this.color }],
            laurel: OhmTrimDrawing.emptyLaurel,
            beads: OhmTrimDrawing.emptyBeads,
        };
    }

    public beaded(): OhmTrimPieces {
        const count = Math.max(OhmTrim.minimumDetail, this.detail) * 2;
        const center = this.size / 2;
        const radius = this.size * OhmTrim.beadRadiusFraction * this.weight;
        const ringRadius = this.size * OhmTrim.beadedRingRadius;
        const beads: TrimBead[] = [];
        for (let index = 0; index < count; index++) {
            const angle = (index / count) * 2 * Math.PI - Math.PI / 2;
            beads.push({
                cx: center + Math.cos(angle) * ringRadius,
                cy: center + Math.sin(angle) * ringRadius,
                r: radius,
            });
        }
        return {
            paths: OhmTrimDrawing.emptyPaths,
            laurel: OhmTrimDrawing.emptyLaurel,
            beads: [{ fill: this.color, beads }],
        };
    }

    private plateRings(trim: OhmTrim): OhmTrimPieces {
        const paths: PathShape[] = trim.rings.map((ring) => ({
            d: new OhmPlatePath(this.scaledPlate(ring.scale), OhmTrimDrawing.trimSealScallops).of(this.backplate),
            fill: "none",
            stroke: this.color,
            strokeWidth: this.lineWidth * ring.weightMultiplier,
            strokeLinejoin: "round",
        }));
        return { paths, laurel: OhmTrimDrawing.emptyLaurel, beads: OhmTrimDrawing.emptyBeads };
    }

    private scaledPlate(scale: number): Rect {
        const width = this.plate.width * scale;
        const height = this.plate.height * scale;
        return { x: (this.size - width) / 2, y: (this.size - height) / 2, width, height };
    }

    private rayPoint(center: number, angle: number, radiusFraction: number): string {
        const radius = this.size * radiusFraction;
        return `${UnitPath.format(center + Math.cos(angle) * radius)} ${UnitPath.format(center + Math.sin(angle) * radius)}`;
    }

    private laurelBranch(side: number): LaurelBranch {
        const height = this.size * OhmTrim.laurelHeightFraction;
        const gap = this.size * OhmTrim.laurelGapFraction;
        const stemX = this.size / 2 + side * (gap / 2 + height * 0.22);
        const top = (this.size - height) / 2;
        const leaves: LaurelLeaf[] = [];
        for (let index = 0; index < 5; index++) {
            const t = index / 4;
            const cx = stemX + side * Math.sin(t * Math.PI) * height * 0.08;
            const cy = top + height * (0.12 + t * 0.76);
            leaves.push({
                cx: cx - side * height * 0.08,
                cy,
                rx: height * 0.12,
                ry: height * 0.055,
                transform: `rotate(${side * (-35 + t * 20)} ${cx} ${cy})`,
            });
        }
        return {
            fill: this.color,
            stem: {
                d: `M${UnitPath.format(stemX)} ${UnitPath.format(top + height * 0.05)}Q${UnitPath.format(stemX + side * height * 0.12)} ${UnitPath.format(top + height * 0.55)} ${UnitPath.format(stemX)} ${UnitPath.format(top + height)}`,
                fill: "none",
                stroke: this.color,
                strokeWidth: Math.max(0.6, height * (this.weight > OhmTrim.laurelBoldThreshold ? 0.07 : 0.05)),
            },
            leaves,
        };
    }

    // #endregion
}
