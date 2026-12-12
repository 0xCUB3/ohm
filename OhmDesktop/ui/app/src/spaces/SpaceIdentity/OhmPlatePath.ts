import { OhmBackplate, type OhmBackplateVisitor, visitOhmBackplate } from "@ohm/contracts";

import { UnitPath } from "./UnitPath";
import type { Rect } from "./UnitPathCommand";

/**
 * The outline path of a ohm's backplate in a target box, as the Mac's
 * `BrowserSpaceOhmPlateShape`. Fixed backplates scale the core's unit-box
 * path (`OhmBackplate.unitPath`); a seal computes its scallops from the
 * ohm's teeth count through the core's generated visitor.
 */
export class OhmPlatePath implements OhmBackplateVisitor<string> {
    // #region Variables

    private readonly box: Rect;
    private readonly scallops: number;

    // #endregion

    // #region Constructors

    public constructor(box: Rect, scallops: number) {
        this.box = box;
        this.scallops = scallops;
    }

    // #endregion

    // #region Actions - Outlines

    /** The SVG path for `backplate` inside this object's box. */
    public of(backplate: OhmBackplate): string {
        return visitOhmBackplate(backplate, this);
    }

    /** A scalloped seal outline inscribed in `box` with `scallops` lobes. */
    public static scalloped(box: Rect, scallops: number): string {
        const cx = box.x + box.width / 2;
        const cy = box.y + box.height / 2;
        const outer = Math.min(box.width, box.height) / 2;
        const inner = outer * OhmBackplate.scallopInnerRatio;
        const control = outer * OhmBackplate.scallopControlRatio;
        let path = "";
        for (let index = 0; index < scallops; index++) {
            const start = (index / scallops) * 2 * Math.PI - Math.PI / 2;
            const end = ((index + 1) / scallops) * 2 * Math.PI - Math.PI / 2;
            const mid = (start + end) / 2;
            if (index === 0) {
                path += `M${UnitPath.format(cx + Math.cos(start) * inner)} ${UnitPath.format(cy + Math.sin(start) * inner)}`;
            }
            path += `Q${UnitPath.format(cx + Math.cos(mid) * control)} ${UnitPath.format(cy + Math.sin(mid) * control)} ${UnitPath.format(cx + Math.cos(end) * inner)} ${UnitPath.format(cy + Math.sin(end) * inner)}`;
        }
        return `${path}Z`;
    }

    public none(): string {
        return "";
    }

    public circle(): string {
        return this.fixed(OhmBackplate.circle);
    }

    public shield(): string {
        return this.fixed(OhmBackplate.shield);
    }

    public frenchShield(): string {
        return this.fixed(OhmBackplate.frenchShield);
    }

    public diamond(): string {
        return this.fixed(OhmBackplate.diamond);
    }

    public seal(): string {
        return OhmPlatePath.scalloped(this.box, Math.max(OhmBackplate.minimumScallops, this.scallops));
    }

    public hexagon(): string {
        return this.fixed(OhmBackplate.hexagon);
    }

    public octagon(): string {
        return this.fixed(OhmBackplate.octagon);
    }

    public roundedSquare(): string {
        return this.fixed(OhmBackplate.roundedSquare);
    }

    public oval(): string {
        return this.fixed(OhmBackplate.oval);
    }

    public banner(): string {
        return this.fixed(OhmBackplate.banner);
    }

    public badge(): string {
        return this.fixed(OhmBackplate.badge);
    }

    public softShield(): string {
        return this.fixed(OhmBackplate.softShield);
    }

    public softHexagon(): string {
        return this.fixed(OhmBackplate.softHexagon);
    }

    public ribbon(): string {
        return this.fixed(OhmBackplate.ribbon);
    }

    private fixed(backplate: OhmBackplate): string {
        return backplate.unitPath ? UnitPath.scale(backplate.unitPath, this.box) : "";
    }

    // #endregion
}
