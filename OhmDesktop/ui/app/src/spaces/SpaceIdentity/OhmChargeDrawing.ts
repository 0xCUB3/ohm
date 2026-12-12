import {
    type OhmCharge,
    OhmChargeLayout,
    type OhmChargeLayoutVisitor,
    type OhmChargeWeight,
    visitOhmChargeLayout,
} from "@ohm/contracts";

import { OhmChargeGlyph, type OhmChargePieces, type MeasuredGlyph } from "./OhmChargeGlyph";

/**
 * Arranges a ohm's figures on the field according to `OhmChargeLayout`
 * through the core's generated visitor, reading base scales and spacing from
 * each layout member, as the Mac's `BrowserSpaceOhmChargeView`.
 */
export class OhmChargeDrawing implements OhmChargeLayoutVisitor<void> {
    // #region Variables

    private readonly charge: OhmCharge;
    private readonly scale: number;
    private readonly offset: number;
    private readonly weight: OhmChargeWeight;
    private readonly paint: string;
    private readonly solid: string;
    private readonly size: number;
    private readonly id: string;
    private readonly pieces: OhmChargePieces;
    private placedCount: number;

    // #endregion

    // #region Constructors

    public constructor(
        charge: OhmCharge,
        scale: number,
        offset: number,
        weight: OhmChargeWeight,
        paint: string,
        solid: string,
        size: number,
        id: string,
    ) {
        this.charge = charge;
        this.scale = scale;
        this.offset = offset;
        this.weight = weight;
        this.paint = paint;
        this.solid = solid;
        this.size = size;
        this.id = id;
        this.pieces = { drawings: [], symbols: [], texts: [] };
        this.placedCount = 0;
    }

    // #endregion

    // #region Actions - Layout

    /** Arranges the charge figures in `layout` and returns the typed figure collections. */
    public arranged(layout: OhmChargeLayout): OhmChargePieces {
        visitOhmChargeLayout(layout, this);
        return this.pieces;
    }

    public single(): void {
        const center = this.size / 2;
        this.place(this.glyph(OhmChargeLayout.single), center, center);
    }

    public paired(): void {
        const g = this.glyph(OhmChargeLayout.paired);
        this.row([g, g], this.size * OhmChargeLayout.paired.horizontalSpacing, this.size / 2);
    }

    public trio(): void {
        const g = this.glyph(OhmChargeLayout.trio);
        const vertical = this.size * OhmChargeLayout.trio.verticalSpacing;
        const horizontal = this.size * OhmChargeLayout.trio.horizontalSpacing;
        const top = this.size / 2 - (g.height * 2 + vertical) / 2;
        this.row([g], 0, top + g.height / 2);
        this.row([g, g], horizontal, top + g.height + vertical + g.height / 2);
    }

    public quad(): void {
        const g = this.glyph(OhmChargeLayout.quad);
        const vertical = this.size * OhmChargeLayout.quad.verticalSpacing;
        const horizontal = this.size * OhmChargeLayout.quad.horizontalSpacing;
        const top = this.size / 2 - (g.height * 2 + vertical) / 2;
        this.row([g, g], horizontal, top + g.height / 2);
        this.row([g, g], horizontal, top + g.height + vertical + g.height / 2);
    }

    public ring(): void {
        const g = this.glyph(OhmChargeLayout.ring);
        const center = this.size / 2;
        const radius = this.size * OhmChargeLayout.ringRadiusFraction;
        for (let index = 0; index < OhmChargeLayout.ringCount; index++) {
            const angle = (index / OhmChargeLayout.ringCount) * 2 * Math.PI - Math.PI / 2;
            this.place(g, center + Math.cos(angle) * radius, center + Math.sin(angle) * radius);
        }
    }

    private glyph(layout: OhmChargeLayout): MeasuredGlyph {
        return new OhmChargeGlyph(
            this.charge,
            this.size * layout.baseScale * this.scale,
            this.weight,
            this.paint,
            this.solid,
            this.id,
        ).resolve();
    }

    private place(glyph: MeasuredGlyph, cx: number, cy: number): void {
        const dy = this.size * this.offset;
        glyph.place(cx - glyph.width / 2, cy - glyph.height / 2 + dy, this.placedCount, this.pieces);
        this.placedCount += 1;
    }

    private row(glyphs: readonly MeasuredGlyph[], spacing: number, cy: number): void {
        let total = spacing * (glyphs.length - 1);
        for (const glyph of glyphs) total += glyph.width;
        let x = this.size / 2 - total / 2;
        for (const glyph of glyphs) {
            this.place(glyph, x + glyph.width / 2, cy);
            x += glyph.width + spacing;
        }
    }

    // #endregion
}
