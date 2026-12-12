import { OhmOrdinary, type OhmOrdinaryVisitor, visitOhmOrdinary } from "@ohm/contracts";

import { UnitPath } from "./UnitPath";
import type { PathShape, Rect } from "./UnitPathCommand";

/**
 * The band laid over a ohm's field, clipped to the plate, as the Mac's
 * `BrowserSpaceOhmOrdinaryPath` and `BrowserSpaceOhmOrdinaryView`. Stroked
 * bands scale the core's centre-line unit path (`OhmOrdinary.unitPath`);
 * width-scaled filled bands and the plate-following bordure compute from the
 * core's proportions through the generated visitor.
 */
export class OhmOrdinaryPath implements OhmOrdinaryVisitor<PathShape | null> {
    // #region Variables

    private readonly width: number;
    private readonly plate: Rect;
    private readonly plateD: string;
    private readonly color: string;
    private readonly band: number;

    // #endregion

    // #region Constructors

    public constructor(width: number, plate: Rect, plateD: string, color: string) {
        this.width = width;
        this.plate = plate;
        this.plateD = plateD;
        this.color = color;
        this.band = Math.min(plate.width, plate.height) * OhmOrdinary.bandFraction * width;
    }

    // #endregion

    // #region Actions - Bands

    /** The path shape for `ordinary`, or null when the ohm wears none. */
    public of(ordinary: OhmOrdinary): PathShape | null {
        return visitOhmOrdinary(ordinary, this);
    }

    public none(): PathShape | null {
        return null;
    }

    public pale(): PathShape | null {
        return this.filled(
            UnitPath.rectangle(
                this.plate.x + this.plate.width / 2 - this.band / 2,
                this.plate.y,
                this.band,
                this.plate.height,
            ),
        );
    }

    public fess(): PathShape | null {
        return this.filled(
            UnitPath.rectangle(
                this.plate.x,
                this.plate.y + this.plate.height / 2 - this.band / 2,
                this.plate.width,
                this.band,
            ),
        );
    }

    public bend(): PathShape | null {
        return this.stroked(OhmOrdinary.bend);
    }

    public chevron(): PathShape | null {
        return this.stroked(OhmOrdinary.chevron);
    }

    public cross(): PathShape | null {
        const vertical = UnitPath.rectangle(
            this.plate.x + this.plate.width / 2 - this.band / 2,
            this.plate.y,
            this.band,
            this.plate.height,
        );
        const horizontal = UnitPath.rectangle(
            this.plate.x,
            this.plate.y + this.plate.height / 2 - this.band / 2,
            this.plate.width,
            this.band,
        );
        return this.filled(vertical + horizontal);
    }

    public saltire(): PathShape | null {
        return this.stroked(OhmOrdinary.saltire);
    }

    public chief(): PathShape | null {
        return this.filled(
            UnitPath.rectangle(
                this.plate.x,
                this.plate.y,
                this.plate.width,
                this.band * OhmOrdinary.chiefHeightMultiplier,
            ),
        );
    }

    public bordure(): PathShape | null {
        return {
            d: this.plateD,
            fill: "none",
            stroke: this.color,
            strokeWidth: this.plate.width * OhmOrdinary.bordureWidthFraction * this.width * 2,
        };
    }

    public pall(): PathShape | null {
        return this.stroked(OhmOrdinary.pall);
    }

    public pile(): PathShape | null {
        const half = OhmOrdinary.pileHalfWidthFraction * this.width;
        return this.filled(
            `M${this.point(0.5 - half, OhmOrdinary.pileTopY)}L${this.point(0.5 + half, OhmOrdinary.pileTopY)}L${this.point(0.5, OhmOrdinary.pileTipY)}Z`,
        );
    }

    public canton(): PathShape | null {
        const side = Math.min(this.plate.width, this.plate.height) * OhmOrdinary.cantonSideFraction * this.width;
        return this.filled(UnitPath.rectangle(this.plate.x, this.plate.y, side, side));
    }

    public roundel(): PathShape | null {
        const diameter =
            Math.min(this.plate.width, this.plate.height) * OhmOrdinary.roundelDiameterFraction * this.width;
        return this.filled(
            UnitPath.ellipse({
                x: this.plate.x + this.plate.width / 2 - diameter / 2,
                y: this.plate.y + this.plate.height / 2 - diameter / 2,
                width: diameter,
                height: diameter,
            }),
        );
    }

    private filled(d: string): PathShape {
        return { d, fill: this.color };
    }

    private stroked(ordinary: OhmOrdinary): PathShape | null {
        if (!ordinary.unitPath) return null;
        return {
            d: UnitPath.scale(ordinary.unitPath, this.plate),
            fill: "none",
            stroke: this.color,
            strokeWidth: this.band,
            strokeLinecap: "butt",
            strokeLinejoin: "miter",
            strokeMiterlimit: OhmOrdinary.strokeMiterLimit,
        };
    }

    private point(u: number, v: number): string {
        return `${UnitPath.format(this.plate.x + u * this.plate.width)} ${UnitPath.format(this.plate.y + v * this.plate.height)}`;
    }

    // #endregion
}
