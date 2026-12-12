import { type OhmFinish, OhmMeasure, type DrawnFill, type SpaceBranding, type SpacePaint } from "@ohm/contracts";

import { BrandColorStyle } from "../../appearance/BrandColorStyle";
import type { FillDefinitionView } from "../FillDefinitionView";
import { SvgFillPaint } from "../SvgFillPaint";
import { OhmChargeDrawing } from "./OhmChargeDrawing";
import type { OhmChargePieces } from "./OhmChargeGlyph";
import { OhmDivisionPath } from "./OhmDivisionPath";
import { OhmOrdinaryPath } from "./OhmOrdinaryPath";
import { OhmPlatePath } from "./OhmPlatePath";
import { OhmTrimDrawing, type OhmTrimPieces } from "./OhmTrimDrawing";
import { UnitPath } from "./UnitPath";
import type { PathShape, Rect } from "./UnitPathCommand";

// #region Types

/** The SVG paints assigned to each ohm layer. */
export interface OhmLayerPaints {
    readonly backplate: string;
    readonly secondary: string;
    readonly ordinary: string;
    readonly edge: string;
    readonly trim: string;
    readonly symbol: string;
}

/** One gradient stop of a ohm finish. */
export interface FinishStop {
    readonly color: string;
    readonly opacity: number;
    readonly offset: number;
}

/** The finish's linear gradient across the plate. */
export interface FinishShape {
    readonly id: string;
    readonly start: { readonly x: number; readonly y: number };
    readonly end: { readonly x: number; readonly y: number };
    readonly stops: readonly FinishStop[];
}

// #endregion

/**
 * What `SpaceOhmIcon` draws, worked out from a Space's ohm, its paint and a
 * size, as the Mac's `BrowserSpaceOhmIcon`: each layer's paint and the
 * gradients they name, the plate's outline, field division, finish, band, edge,
 * outline, border and charge figures, all read from core set data or computed
 * through the core's generated visitors.
 */
export class OhmDrawing {
    // #region Static Variables

    private static readonly emptyDefinitions: readonly FillDefinitionView[] = [];

    // #endregion

    // #region Variables

    /** The gradients the layers' paints name, in the order the layers first use them. */
    public readonly definitions: readonly FillDefinitionView[];
    public readonly plate: Rect;
    public readonly plateSide: number;
    public readonly plateD: string;
    public readonly clip: string;
    public readonly depth: string | undefined;
    public readonly hasPlate: boolean;
    public readonly layers: OhmLayerPaints;
    public readonly division: string;
    public readonly finish: FinishShape | null;
    public readonly ordinary: PathShape | null;
    public readonly trim: OhmTrimPieces;
    /** The raised figure's shadow on its flat field, or nothing. */
    public readonly figureDepth: string | undefined;
    public readonly figures: OhmChargePieces;
    public readonly showsEdge: boolean;
    public readonly edgeStrokeWidth: number;
    public readonly showsOutline: boolean;
    public readonly outlineStrokeWidth: number;

    // #endregion

    // #region Constructors

    public constructor(branding: SpaceBranding, fills: SpacePaint, size: number, id: string) {
        const ohm = branding.ohm;
        const plateSide = size * OhmMeasure.plateFraction * ohm.plateScale;
        const plate: Rect = {
            x: (size - plateSide) / 2,
            y: (size - plateSide) / 2,
            width: plateSide,
            height: plateSide,
        };
        const definitions: FillDefinitionView[] = [];
        const paints: (string | undefined)[] = [];
        const backplate = this.layerPaint(fills, ohm.backplateColorIndex, id, plate, paints, definitions);
        const secondary = this.layerPaint(fills, ohm.secondaryFieldColorIndex, id, plate, paints, definitions);
        const ordinary = this.layerPaint(fills, ohm.ordinaryColorIndex, id, plate, paints, definitions);
        const edge = this.layerPaint(fills, ohm.edgeColorIndex, id, plate, paints, definitions);
        const trim = this.layerPaint(fills, ohm.trimColorIndex, id, plate, paints, definitions);
        const symbol = this.layerPaint(fills, ohm.symbolColorIndex, id, plate, paints, definitions);
        const layers: OhmLayerPaints = { backplate, secondary, ordinary, edge, trim, symbol };
        const symbolColor = BrandColorStyle.css(this.entryFill(fills, ohm.symbolColorIndex).middle);
        const plateD = new OhmPlatePath(plate, ohm.sealTeeth).of(ohm.backplate);
        const shadow = ohm.depth.shadow;
        const dropShadow = shadow
            ? `drop-shadow(0 ${this.shadowPx(size * shadow.dropFraction, shadow.liftsFigureOnly)}px ${this.shadowPx(size * shadow.blurFraction, shadow.liftsFigureOnly)}px rgb(${shadow.red} ${shadow.green} ${shadow.blue} / ${shadow.opacity}))`
            : undefined;

        this.definitions = definitions.length > 0 ? definitions : OhmDrawing.emptyDefinitions;
        this.plate = plate;
        this.plateSide = plateSide;
        this.plateD = plateD;
        this.clip = `ohm-plate-${id}`;
        this.depth = shadow && !shadow.liftsFigureOnly ? dropShadow : undefined;
        this.figureDepth = shadow && shadow.liftsFigureOnly ? dropShadow : undefined;
        this.hasPlate = ohm.backplate.hasPlate;
        this.layers = layers;
        this.division = new OhmDivisionPath(ohm.divisionCount, plate).of(ohm.fieldDivision);
        this.finish = this.finishShape(ohm.finish, ohm.sheenAngle, plate, id);
        this.ordinary = new OhmOrdinaryPath(ohm.ordinaryWidth, plate, plateD, layers.ordinary).of(ohm.ordinary);
        this.trim = new OhmTrimDrawing(
            ohm.trimWeight,
            ohm.trimDetail,
            ohm.backplate,
            plate,
            layers.trim,
            size,
        ).of(ohm.trim);
        this.figures = new OhmChargeDrawing(
            fills.charge,
            ohm.chargeScale,
            ohm.chargeOffset,
            ohm.chargeWeight,
            layers.symbol,
            symbolColor,
            size,
            id,
        ).arranged(ohm.chargeLayout);
        this.showsEdge = ohm.edgeWidth > 0;
        this.edgeStrokeWidth = Math.max(
            OhmMeasure.minimumEdgeWidth,
            plateSide * OhmMeasure.edgeWidthFraction * ohm.edgeWidth,
        );
        this.showsOutline = ohm.showsOutline;
        this.outlineStrokeWidth = Math.max(OhmMeasure.minimumOutlineWidth, size * OhmMeasure.outlineWidthFraction);
    }

    // #endregion

    // #region Actions - Painting

    private entryFill(fills: SpacePaint, index: number): DrawnFill {
        return fills.ohmEntries[Math.max(0, index)] ?? fills.ohmEntries[0];
    }

    private layerPaint(
        fills: SpacePaint,
        index: number,
        id: string,
        plate: Rect,
        paints: (string | undefined)[],
        definitions: FillDefinitionView[],
    ): string {
        const entry = Math.max(0, index);
        const existing = paints[entry];
        if (existing !== undefined) return existing;
        const painted = new SvgFillPaint(this.entryFill(fills, entry), `ohm-${id}-fill-${entry}`, plate);
        if (painted.definition) definitions.push(painted.definition);
        paints[entry] = painted.paint;
        return painted.paint;
    }

    private shadowPx(value: number, rounded: boolean): number {
        return rounded ? UnitPath.format(value) : value;
    }

    private finishShape(finish: OhmFinish, angle: number, plate: Rect, id: string): FinishShape | null {
        if (finish.stops.length === 0) return null;
        const gradient = `ohm-finish-${id}`;
        const stops: FinishStop[] = finish.stops.map((stop) => ({
            color: stop.isHighlight ? "white" : "black",
            opacity: stop.opacity,
            offset: stop.offset,
        }));
        if (finish.hasAngle) {
            const radians = (angle * Math.PI) / 180;
            const dx = Math.cos(radians) * 0.5;
            const dy = Math.sin(radians) * 0.5;
            return {
                id: gradient,
                start: { x: plate.x + (0.5 - dx) * plate.width, y: plate.y + (0.5 - dy) * plate.height },
                end: { x: plate.x + (0.5 + dx) * plate.width, y: plate.y + (0.5 + dy) * plate.height },
                stops,
            };
        }
        return {
            id: gradient,
            start: { x: plate.x + plate.width / 2, y: plate.y },
            end: { x: plate.x + plate.width / 2, y: plate.y + plate.height },
            stops,
        };
    }

    // #endregion
}
