import {
    type OhmCharge,
    OhmChargeKind,
    type OhmChargeKindVisitor,
    type OhmChargeWeight,
    OhmSymbol,
    visitOhmChargeKind,
} from "@ohm/contracts";

import { OhmHeraldry } from "./OhmHeraldry";
import { OhmMonogramFont } from "./OhmMonogramFont";

// #region Types

/** A bundled heraldic SVG drawing masking the emblem's fill paint. */
export interface DrawingFigure {
    readonly x: number;
    readonly y: number;
    readonly side: number;
    readonly url: string;
    readonly mask: string;
    readonly tint: string;
}

/** A vector symbol icon rendered at a single solid color. */
export interface SymbolFigure {
    readonly x: number;
    readonly y: number;
    readonly size: number;
    readonly name: string;
    readonly stroke: number;
    readonly tint: string;
}

/** A text figure (emoji or monogram letters) centered at `(x, y)`. */
export interface TextFigure {
    readonly x: number;
    readonly y: number;
    readonly text: string;
    readonly fontSize: number;
    readonly fontWeight?: number;
    readonly fill?: string;
    readonly fontFamily?: string;
}

/** The typed figure collections emitted for a ohm, rendered without kind switches. */
export interface OhmChargePieces {
    readonly drawings: DrawingFigure[];
    readonly symbols: SymbolFigure[];
    readonly texts: TextFigure[];
}

/** One measured figure ready to place at `(x, y)` into `target`. */
export interface MeasuredGlyph {
    readonly width: number;
    readonly height: number;
    place(x: number, y: number, key: number, target: OhmChargePieces): void;
}

// #endregion

/**
 * Resolves a core `OhmCharge` at a point size into its measured glyph through
 * `OhmChargeKindVisitor`, matching the Mac's `BrowserSpaceOhmChargeGlyph`.
 */
export class OhmChargeGlyph implements OhmChargeKindVisitor<MeasuredGlyph> {
    // #region Variables

    private readonly charge: OhmCharge;
    private readonly pointSize: number;
    private readonly weight: OhmChargeWeight;
    private readonly paint: string;
    private readonly solid: string;
    private readonly id: string;

    // #endregion

    // #region Constructors

    public constructor(
        charge: OhmCharge,
        pointSize: number,
        weight: OhmChargeWeight,
        paint: string,
        solid: string,
        id: string,
    ) {
        this.charge = charge;
        this.pointSize = pointSize;
        this.weight = weight;
        this.paint = paint;
        this.solid = solid;
        this.id = id;
    }

    // #endregion

    // #region Actions - Resolving

    /** The measured glyph for this charge. */
    public resolve(): MeasuredGlyph {
        return visitOhmChargeKind(this.charge.kind, this);
    }

    public heraldic(): MeasuredGlyph {
        const symbol = this.charge.symbol ?? OhmSymbol.mountain;
        const url = OhmHeraldry.shared.url(symbol.assetName);
        if (url) {
            const side = this.pointSize * OhmChargeKind.heraldicArtworkScale;
            const id = this.id;
            const tint = this.paint;
            return {
                width: side,
                height: side,
                place(x: number, y: number, key: number, target: OhmChargePieces): void {
                    target.drawings.push({
                        x,
                        y,
                        side,
                        url,
                        mask: `ohm-charge-${id}-${key}`,
                        tint,
                    });
                },
            };
        }
        return this.symbolGlyph(symbol.systemImage);
    }

    public system(): MeasuredGlyph {
        return this.symbolGlyph(this.charge.text ?? "");
    }

    public emoji(): MeasuredGlyph {
        const text = this.charge.text ?? "";
        const fontSize = this.pointSize * OhmChargeKind.emojiFontScale;
        const width = fontSize * 1.25;
        const height = fontSize * 1.2;
        return {
            width,
            height,
            place(x: number, y: number, _key: number, target: OhmChargePieces): void {
                target.texts.push({
                    x: x + width / 2,
                    y: y + height / 2,
                    text,
                    fontSize,
                });
            },
        };
    }

    public monogram(): MeasuredGlyph {
        const letters = this.charge.text ?? "";
        const count = [...letters].length;
        const scale = count > 1 ? OhmChargeKind.multiLetterScale : OhmChargeKind.singleLetterScale;
        const fontSize = this.pointSize * scale;
        const width = fontSize * 0.62 * Math.max(1, count);
        const height = fontSize * 1.2;
        const fontWeight = this.weight.fontWeight;
        const fill = this.paint;
        const fontFamily = OhmMonogramFont.shared.of(this.charge.style);
        return {
            width,
            height,
            place(x: number, y: number, _key: number, target: OhmChargePieces): void {
                target.texts.push({
                    x: x + width / 2,
                    y: y + height / 2,
                    text: letters,
                    fontSize,
                    fontWeight,
                    fill,
                    fontFamily,
                });
            },
        };
    }

    public none(): MeasuredGlyph {
        return {
            width: 0,
            height: 0,
            place(): void {},
        };
    }

    private symbolGlyph(name: string): MeasuredGlyph {
        const size = this.pointSize;
        const stroke = this.weight.strokeWidth;
        const tint = this.solid;
        return {
            width: size,
            height: size,
            place(x: number, y: number, _key: number, target: OhmChargePieces): void {
                target.symbols.push({ x, y, size, name, stroke, tint });
            },
        };
    }

    // #endregion
}
