import { GrainTexture } from "../../shell/SpaceBanner/GrainTexture";

/**
 * OhmGrainTile: the Mac's paper grain as one 512-point tile at a density
 * of specks a square point, drawn once for each density and scale and then
 * repeated, light and dark specks in turn from the same seed as the banner's,
 * wrapped at the tile's edges so the repeat shows no seam.
 */
export class GrainTile {
    // #region Static Variables

    /** OhmGrainTile's side: the grain repeats every 512 points, however large what it covers. */
    public static readonly side = 512;

    /** The light specks, then the dark, each with its fill; the light take the even samples, the dark the odd. */
    private static readonly specks: readonly (readonly [boolean, string])[] = [
        [true, "rgb(255 255 255 / 0.46)"],
        [false, "rgb(0 0 0 / 0.38)"],
    ];

    /** The tiles drawn so far, by density and scale. */
    private static readonly drawn = new Map<string, GrainTile>();

    // #endregion

    // #region Variables

    /** The tile as an image address, for a repeated background. */
    public readonly url: string;

    // #endregion

    // #region Constructors

    private constructor(density: number, scale: number) {
        const side = GrainTile.side;
        const canvas = document.createElement("canvas");
        canvas.width = Math.round(side * scale);
        canvas.height = Math.round(side * scale);
        const context = canvas.getContext("2d");
        if (context) this.draw(context, density, scale);
        this.url = canvas.toDataURL("image/png");
    }

    // #endregion

    // #region Actions - Drawing

    /** The tile at `density` for the screen's scale now, drawn the first time it is asked for. */
    public static of(density: number): GrainTile {
        const scale = window.devicePixelRatio || 1;
        const key = `${density}@${scale}`;
        let tile = GrainTile.drawn.get(key);
        if (!tile) {
            tile = new GrainTile(density, scale);
            GrainTile.drawn.set(key, tile);
        }
        return tile;
    }

    private draw(context: CanvasRenderingContext2D, density: number, scale: number): void {
        const side = GrainTile.side;
        context.setTransform(scale, 0, 0, scale, 0, 0);
        const count = Math.min(GrainTexture.samples.length, Math.round(side * side * density));
        for (const [light, fill] of GrainTile.specks) {
            context.fillStyle = fill;
            context.beginPath();
            for (let index = light ? 0 : 1; index < count; index += 2) {
                const [x, y, diameter] = GrainTexture.samples[index];
                const radius = diameter / 2;
                for (const dx of [0, -side, side]) {
                    for (const dy of [0, -side, side]) {
                        const cx = x * side + dx;
                        const cy = y * side + dy;
                        if (cx < -radius || cx > side + radius || cy < -radius || cy > side + radius) continue;
                        context.moveTo(cx + radius, cy);
                        context.arc(cx, cy, radius, 0, Math.PI * 2);
                    }
                }
            }
            context.fill();
        }
    }

    // #endregion
}
