import {
    type DrawnFill,
    SpaceBannerPattern,
    type SpaceBannerPatternVisitor,
    visitSpaceBannerPattern,
} from "@ohm/contracts";

import type { FillDefinitionView } from "../../spaces/FillDefinitionView";
import { type FillBox, SvgFillPaint } from "../../spaces/SvgFillPaint";

// #region Types

/** A rectangular shape in a Space banner's SVG field. */
export interface BannerRect {
    readonly x?: number;
    readonly y?: number;
    readonly width: number;
    readonly height: number;
    readonly fill: string;
    readonly fillOpacity?: number;
}

/** A polygonal shape in a Space banner's SVG field. */
export interface BannerPolygon {
    readonly points: string;
    readonly fill: string;
    readonly fillOpacity?: number;
}

// #endregion

/**
 * Turns a core `SpaceBannerPattern` into SVG rectangles, polygons and gradient
 * definitions, as the Mac's `BrowserSpaceBannerField`. Fixed patterns scale the
 * unit-box regions carried on their core member (`SpaceBannerPattern.rects` and
 * `polygons`); tiled patterns (stripes, checkered, lozenges) compute their
 * pixel-sized cells through the core's generated visitor.
 */
export class BannerPatternShapes implements SpaceBannerPatternVisitor<void> {
    // #region Variables

    private readonly fills: readonly DrawnFill[];
    private readonly id: string;
    private readonly width: number;
    private readonly height: number;
    private readonly whole: FillBox;
    private readonly wholePaints: Map<number, string>;

    /** The gradient definitions emitted for this banner field. */
    public readonly definitions: FillDefinitionView[];
    /** The rectangles in drawing order. */
    public readonly rects: BannerRect[];
    /** The polygons in drawing order, drawn after `rects`. */
    public readonly polygons: BannerPolygon[];

    // #endregion

    // #region Constructors

    public constructor(fills: readonly DrawnFill[], id: string, width: number, height: number) {
        this.fills = fills;
        this.id = id;
        this.width = width;
        this.height = height;
        this.whole = { x: 0, y: 0, width, height };
        this.wholePaints = new Map();
        this.definitions = [];
        this.rects = [];
        this.polygons = [];
    }

    // #endregion

    // #region Actions - Drawing

    /** Populates `definitions`, `rects`, and `polygons` for `pattern`. */
    public draw(pattern: SpaceBannerPattern): void {
        visitSpaceBannerPattern(pattern, this);
    }

    public solid(): void {
        this.fixed(SpaceBannerPattern.solid);
    }

    public split(): void {
        this.fixed(SpaceBannerPattern.split);
    }

    public bands(): void {
        this.fixed(SpaceBannerPattern.bands);
    }

    public diagonal(): void {
        this.fixed(SpaceBannerPattern.diagonal);
    }

    public chevron(): void {
        this.fixed(SpaceBannerPattern.chevron);
    }

    public quartered(): void {
        this.fixed(SpaceBannerPattern.quartered);
    }

    public stripes(): void {
        this.fixed(SpaceBannerPattern.stripes);
        const second = this.wholePaint(1);
        const { cell, rows, columns } = this.tileGrid();
        for (let row = 0; row < rows; row++) {
            for (let column = 0; column < columns; column++) {
                if (column % 2 === 0) {
                    this.rects.push({
                        x: column * cell,
                        y: row * cell,
                        width: cell,
                        height: cell,
                        fill: second,
                        fillOpacity: SpaceBannerPattern.tileOpacity,
                    });
                }
            }
        }
    }

    public checkered(): void {
        this.fixed(SpaceBannerPattern.checkered);
        const second = this.wholePaint(1);
        const { cell, rows, columns } = this.tileGrid();
        for (let row = 0; row < rows; row++) {
            for (let column = 0; column < columns; column++) {
                if ((row + column) % 2 === 0) {
                    this.rects.push({
                        x: column * cell,
                        y: row * cell,
                        width: cell,
                        height: cell,
                        fill: second,
                        fillOpacity: SpaceBannerPattern.tileOpacity,
                    });
                }
            }
        }
    }

    public lozenges(): void {
        this.fixed(SpaceBannerPattern.lozenges);
        const second = this.wholePaint(1);
        const third = this.wholePaint(2);
        const { cell, rows, columns } = this.tileGrid();
        const half = cell / 2;
        for (let row = 0; row < rows; row++) {
            for (let column = 0; column < columns; column++) {
                const x = column * cell;
                const y = row * cell;
                this.polygons.push({
                    points: `${x + half},${y} ${x + cell},${y + half} ${x + half},${y + cell} ${x},${y + half}`,
                    fill: (row + column) % 2 === 0 ? second : third,
                    fillOpacity: SpaceBannerPattern.tileOpacity,
                });
            }
        }
    }

    private fixed(pattern: SpaceBannerPattern): void {
        for (const region of pattern.rects) {
            const x = region.x * this.width;
            const y = region.y * this.height;
            const width = region.width * this.width;
            const height = region.height * this.height;
            const fill = region.usesOwnFillBox
                ? this.paint(region.colorSlot, { x, y, width, height })
                : this.wholePaint(region.colorSlot);
            const rect: BannerRect = {
                x: region.x > 0 ? x : undefined,
                y: region.y > 0 ? y : undefined,
                width,
                height,
                fill,
            };
            this.rects.push(rect);
        }
        for (const region of pattern.polygons) {
            const points = region.points.map((point) => `${point.x * this.width},${point.y * this.height}`).join(" ");
            this.polygons.push({
                points,
                fill: this.wholePaint(region.colorSlot),
            });
        }
    }

    private tileGrid(): { readonly cell: number; readonly rows: number; readonly columns: number } {
        const cell = Math.max(SpaceBannerPattern.minimumCellSize, this.width / SpaceBannerPattern.cellsAcrossWidth);
        const rows = Math.min(SpaceBannerPattern.maximumGridExtent, Math.ceil(this.height / cell) + 1);
        const columns = Math.min(SpaceBannerPattern.maximumGridExtent, Math.ceil(this.width / cell) + 1);
        return { cell, rows, columns };
    }

    private wholePaint(slot: number): string {
        const existing = this.wholePaints.get(slot);
        if (existing !== undefined) return existing;
        const value = this.paint(slot, this.whole);
        this.wholePaints.set(slot, value);
        return value;
    }

    private paint(slot: number, box: FillBox): string {
        const index = Math.min(slot, this.fills.length - 1);
        const painted = new SvgFillPaint(this.fills[index], `${this.id}-${this.definitions.length}`, box);
        if (painted.definition) this.definitions.push(painted.definition);
        return painted.paint;
    }

    // #endregion
}
