import { type Rect, UnitPathCommand } from "./UnitPathCommand";

// #region Types

/** One parsed SVG command and its unit-box numbers. */
interface ParsedSegment {
    readonly command: UnitPathCommand;
    readonly numbers: readonly number[];
}

// #endregion

/**
 * A parsed unit-box SVG path (0 to 1 on both axes) that caches its parsed
 * segments and scaled output per target box, so scaling a fixed ohm part at
 * frame rate avoids re-parsing path strings or recomputing trigonometry.
 */
export class UnitPath {
    // #region Static Variables

    private static readonly commandPattern = /([MLQCAHVZhv])([^MLQCAHVZhv]*)/g;
    private static readonly numberPattern = /-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g;
    private static readonly maximumScaledEntries = 256;
    private static readonly parsedCache = new Map<string, UnitPath>();

    // #endregion

    // #region Variables

    private readonly segments: readonly ParsedSegment[];
    private readonly scaledCache: Map<string, string>;

    // #endregion

    // #region Constructors

    private constructor(source: string) {
        const segments: ParsedSegment[] = [];
        for (const match of source.matchAll(UnitPath.commandPattern)) {
            const command = UnitPathCommand.named(match[1]);
            if (!command) continue;
            const body = match[2];
            const numbers: number[] = [];
            for (const token of body.matchAll(UnitPath.numberPattern)) {
                numbers.push(Number(token[0]));
            }
            segments.push({ command, numbers });
        }
        this.segments = segments;
        this.scaledCache = new Map();
    }

    // #endregion

    // #region Actions - Scaling

    /** Scales the core's unit-box path `source` onto `box`, caching parsed segments and scaled strings. */
    public static scale(source: string, box: Rect): string {
        let parsed = UnitPath.parsedCache.get(source);
        if (!parsed) {
            parsed = new UnitPath(source);
            UnitPath.parsedCache.set(source, parsed);
        }
        return parsed.inBox(box);
    }

    /** Formats a coordinate to three decimal places without trailing zeroes. */
    public static format(value: number): number {
        return UnitPathCommand.format(value);
    }

    /** An SVG subpath for a rectangle at `(x, y)` of `(width, height)`. */
    public static rectangle(x: number, y: number, width: number, height: number): string {
        const f = UnitPathCommand.format;
        return `M${f(x)} ${f(y)}h${f(width)}v${f(height)}h${f(-width)}Z`;
    }

    /** An SVG subpath for an ellipse inscribed in `box`. */
    public static ellipse(box: Rect): string {
        const f = UnitPathCommand.format;
        const rx = box.width / 2;
        const ry = box.height / 2;
        const cx = box.x + rx;
        const cy = box.y + ry;
        return `M${f(cx - rx)} ${f(cy)}A${f(rx)} ${f(ry)} 0 1 0 ${f(cx + rx)} ${f(cy)}A${f(rx)} ${f(ry)} 0 1 0 ${f(cx - rx)} ${f(cy)}Z`;
    }

    /** Scales this parsed unit path onto `box`. */
    public inBox(box: Rect): string {
        const key = `${box.x},${box.y},${box.width},${box.height}`;
        const cached = this.scaledCache.get(key);
        if (cached !== undefined) return cached;
        let output = "";
        for (const segment of this.segments) {
            output += segment.command.emit(segment.numbers, box);
        }
        if (this.scaledCache.size >= UnitPath.maximumScaledEntries) this.scaledCache.clear();
        this.scaledCache.set(key, output);
        return output;
    }

    // #endregion
}
