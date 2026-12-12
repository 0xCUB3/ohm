import {
    type SpaceBranding,
    type SpacePaint,
    type SpaceThemeModeVisitor,
    SpaceWell,
    visitSpaceThemeMode,
} from "@ohm/contracts";

import type { FillDefinitionView } from "../../spaces/FillDefinitionView";
import { SvgFillPaint } from "../../spaces/SvgFillPaint";
import { BannerPatternShapes, type BannerPolygon, type BannerRect } from "./BannerPatternShapes";

/**
 * A Space banner's SVG field for a given look, paint and dimensions, as the
 * Mac's `BrowserSpaceThemeField`: dispatches `SpaceThemeMode` through the
 * core's generated visitor into either a gradient field (`BrowserSpaceGradientField`)
 * or a patterned banner (`BannerPatternShapes`).
 */
export class BannerField implements SpaceThemeModeVisitor<void> {
    // #region Variables

    private readonly branding: SpaceBranding;
    private readonly paint: SpacePaint;
    private readonly id: string;
    private readonly width: number;
    private readonly height: number;

    /** The gradient definitions emitted for this banner field. */
    public readonly definitions: readonly FillDefinitionView[];
    /** The rectangles in drawing order. */
    public readonly rects: readonly BannerRect[];
    /** The polygons in drawing order, drawn after `rects`. */
    public readonly polygons: readonly BannerPolygon[];

    private builtDefinitions: FillDefinitionView[];
    private builtRects: BannerRect[];
    private builtPolygons: BannerPolygon[];

    // #endregion

    // #region Constructors

    public constructor(branding: SpaceBranding, paint: SpacePaint, id: string, width: number, height: number) {
        this.branding = branding;
        this.paint = paint;
        this.id = id;
        this.width = width;
        this.height = height;
        this.builtDefinitions = [];
        this.builtRects = [];
        this.builtPolygons = [];
        visitSpaceThemeMode(branding.themeMode, this);
        this.definitions = this.builtDefinitions;
        this.rects = this.builtRects;
        this.polygons = this.builtPolygons;
    }

    // #endregion

    // #region Actions - Modes

    public banner(): void {
        const shapes = new BannerPatternShapes(this.paint.slots, this.id, this.width, this.height);
        shapes.draw(this.branding.bannerPattern);
        this.builtDefinitions = shapes.definitions;
        this.builtRects = shapes.rects;
        this.builtPolygons = shapes.polygons;
    }

    public gradient(): void {
        const fill = this.paint.wells[SpaceWell.background.slot];
        const painted = new SvgFillPaint(fill, `${this.id}-gradient`, {
            x: 0,
            y: 0,
            width: this.width,
            height: this.height,
        });
        this.builtDefinitions = painted.definition ? [painted.definition] : [];
        this.builtRects = [{ width: this.width, height: this.height, fill: painted.paint }];
        this.builtPolygons = [];
    }

    // #endregion
}
