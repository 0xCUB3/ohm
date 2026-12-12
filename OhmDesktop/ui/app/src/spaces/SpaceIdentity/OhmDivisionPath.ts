import { OhmFieldDivision, type OhmFieldDivisionVisitor, visitOhmFieldDivision } from "@ohm/contracts";

import { UnitPath } from "./UnitPath";
import type { Rect } from "./UnitPathCommand";

/**
 * The second-color region of a ohm's field inside a plate box, as the Mac's
 * `BrowserSpaceOhmDivisionShape`. Fixed divisions scale the core's unit-box
 * path (`OhmFieldDivision.unitPath`); counted divisions compute their
 * repeating pieces through the core's generated visitor.
 */
export class OhmDivisionPath implements OhmFieldDivisionVisitor<string> {
    // #region Variables

    private readonly count: number;
    private readonly box: Rect;

    // #endregion

    // #region Constructors

    public constructor(count: number, box: Rect) {
        this.count = count;
        this.box = box;
    }

    // #endregion

    // #region Actions - Divisions

    /** The SVG path for `division` inside this object's box. */
    public of(division: OhmFieldDivision): string {
        return visitOhmFieldDivision(division, this);
    }

    public plain(): string {
        return "";
    }

    public perPale(): string {
        return this.fixed(OhmFieldDivision.perPale);
    }

    public perFess(): string {
        return this.fixed(OhmFieldDivision.perFess);
    }

    public perBend(): string {
        return this.fixed(OhmFieldDivision.perBend);
    }

    public perChevron(): string {
        return this.fixed(OhmFieldDivision.perChevron);
    }

    public quarterly(): string {
        return this.fixed(OhmFieldDivision.quarterly);
    }

    public perSaltire(): string {
        return this.fixed(OhmFieldDivision.perSaltire);
    }

    public gyronny(): string {
        const wedges = Math.max(OhmFieldDivision.minimumCount, this.count) * 2;
        const cx = this.box.x + this.box.width / 2;
        const cy = this.box.y + this.box.height / 2;
        const radius = Math.max(this.box.width, this.box.height);
        let path = "";
        for (let index = 0; index < wedges; index += 2) {
            const start = (index / wedges) * 2 * Math.PI - Math.PI / 2;
            const end = ((index + 1) / wedges) * 2 * Math.PI - Math.PI / 2;
            path += `M${UnitPath.format(cx)} ${UnitPath.format(cy)}L${UnitPath.format(cx + Math.cos(start) * radius)} ${UnitPath.format(cy + Math.sin(start) * radius)}L${UnitPath.format(cx + Math.cos(end) * radius)} ${UnitPath.format(cy + Math.sin(end) * radius)}Z`;
        }
        return path;
    }

    public barry(): string {
        const bands = Math.max(OhmFieldDivision.minimumCount, this.count);
        const bandHeight = this.box.height / bands;
        let path = "";
        for (let index = 1; index < bands; index += 2) {
            path += UnitPath.rectangle(this.box.x, this.box.y + index * bandHeight, this.box.width, bandHeight);
        }
        return path;
    }

    public paly(): string {
        const bands = Math.max(OhmFieldDivision.minimumCount, this.count);
        const bandWidth = this.box.width / bands;
        let path = "";
        for (let index = 1; index < bands; index += 2) {
            path += UnitPath.rectangle(this.box.x + index * bandWidth, this.box.y, bandWidth, this.box.height);
        }
        return path;
    }

    public checky(): string {
        const cells = Math.max(OhmFieldDivision.minimumCount, this.count);
        const cellWidth = this.box.width / cells;
        const cellHeight = this.box.height / cells;
        let path = "";
        for (let row = 0; row < cells; row++) {
            for (let column = 0; column < cells; column++) {
                if ((row + column) % 2 === 1) {
                    path += UnitPath.rectangle(
                        this.box.x + column * cellWidth,
                        this.box.y + row * cellHeight,
                        cellWidth,
                        cellHeight,
                    );
                }
            }
        }
        return path;
    }

    private fixed(division: OhmFieldDivision): string {
        return division.unitPath ? UnitPath.scale(division.unitPath, this.box) : "";
    }

    // #endregion
}
