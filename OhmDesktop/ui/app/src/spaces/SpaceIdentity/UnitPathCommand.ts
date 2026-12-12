import type { SVGAttributes } from "svelte/elements";

// #region Types

/** A rectangular box in SVG user coordinates. */
export interface Rect {
    readonly x: number;
    readonly y: number;
    readonly width: number;
    readonly height: number;
}

/** A path as a ohm strokes or fills it. */
export interface PathShape {
    readonly d: string;
    readonly fill: string;
    readonly stroke?: string;
    readonly strokeWidth?: number;
    readonly strokeLinecap?: SVGAttributes<SVGPathElement>["stroke-linecap"];
    readonly strokeLinejoin?: SVGAttributes<SVGPathElement>["stroke-linejoin"];
    readonly strokeMiterlimit?: number;
}

// #endregion

/**
 * One SVG path command in a unit-box outline (0 to 1 on both axes), carrying
 * its own scaling behavior onto a target rectangle so scaling needs no switch
 * or string comparison.
 */
export class UnitPathCommand {
    // #region Static Variables

    /** Absolute move command (`M x y`). */
    public static readonly move = new UnitPathCommand("M", UnitPathCommand.emitPairs);

    /** Absolute line-to command (`L x y`). */
    public static readonly line = new UnitPathCommand("L", UnitPathCommand.emitPairs);

    /** Absolute quadratic Bezier curve (`Q cx cy x y`). */
    public static readonly quadratic = new UnitPathCommand("Q", UnitPathCommand.emitPairs);

    /** Absolute cubic Bezier curve (`C c1x c1y c2x c2y x y`). */
    public static readonly cubic = new UnitPathCommand("C", UnitPathCommand.emitPairs);

    /** Absolute horizontal line-to (`H x`). */
    public static readonly horizontal = new UnitPathCommand("H", UnitPathCommand.emitHorizontal);

    /** Absolute vertical line-to (`V y`). */
    public static readonly vertical = new UnitPathCommand("V", UnitPathCommand.emitVertical);

    /** Relative horizontal line-to (`h dx`). */
    public static readonly relativeHorizontal = new UnitPathCommand("h", UnitPathCommand.emitRelativeHorizontal);

    /** Relative vertical line-to (`v dy`). */
    public static readonly relativeVertical = new UnitPathCommand("v", UnitPathCommand.emitRelativeVertical);

    /** Elliptical arc (`A rx ry rot large sweep x y`). */
    public static readonly arc = new UnitPathCommand("A", UnitPathCommand.emitArc);

    /** Close subpath (`Z`). */
    public static readonly close = new UnitPathCommand("Z", UnitPathCommand.emitClose);

    /** Every path command accepted in a core unit-box path. */
    public static readonly all: readonly UnitPathCommand[] = [
        UnitPathCommand.move,
        UnitPathCommand.line,
        UnitPathCommand.quadratic,
        UnitPathCommand.cubic,
        UnitPathCommand.horizontal,
        UnitPathCommand.vertical,
        UnitPathCommand.relativeHorizontal,
        UnitPathCommand.relativeVertical,
        UnitPathCommand.arc,
        UnitPathCommand.close,
    ];

    private static readonly byLetter: ReadonlyMap<string, UnitPathCommand> = new Map(
        UnitPathCommand.all.map((command) => [command.letter, command]),
    );

    // #endregion

    // #region Variables

    /** The SVG command letter. */
    public readonly letter: string;
    private readonly emitSegment: (letter: string, numbers: readonly number[], box: Rect) => string;

    // #endregion

    // #region Constructors

    private constructor(
        letter: string,
        emitSegment: (letter: string, numbers: readonly number[], box: Rect) => string,
    ) {
        this.letter = letter;
        this.emitSegment = emitSegment;
    }

    // #endregion

    // #region Actions - Lookup

    /** The command for SVG command `letter`, or undefined if unrecognized. */
    public static named(letter: string): UnitPathCommand | undefined {
        return UnitPathCommand.byLetter.get(letter);
    }

    // #endregion

    // #region Actions - Scaling

    /** Formats a coordinate to three decimal places without trailing zeroes, matching SVG path output. */
    public static format(value: number): number {
        return Number(value.toFixed(3));
    }

    /** Scales this command's unit-box `numbers` onto `box` and emits its SVG path segment. */
    public emit(numbers: readonly number[], box: Rect): string {
        return this.emitSegment(this.letter, numbers, box);
    }

    private static emitPairs(letter: string, numbers: readonly number[], box: Rect): string {
        let output = letter;
        for (let index = 0; index < numbers.length; index += 2) {
            if (index > 0) output += " ";
            const x = UnitPathCommand.format(box.x + numbers[index] * box.width);
            const y = UnitPathCommand.format(box.y + numbers[index + 1] * box.height);
            output += `${x} ${y}`;
        }
        return output;
    }

    private static emitHorizontal(letter: string, numbers: readonly number[], box: Rect): string {
        let output = letter;
        for (let index = 0; index < numbers.length; index++) {
            if (index > 0) output += " ";
            output += `${UnitPathCommand.format(box.x + numbers[index] * box.width)}`;
        }
        return output;
    }

    private static emitVertical(letter: string, numbers: readonly number[], box: Rect): string {
        let output = letter;
        for (let index = 0; index < numbers.length; index++) {
            if (index > 0) output += " ";
            output += `${UnitPathCommand.format(box.y + numbers[index] * box.height)}`;
        }
        return output;
    }

    private static emitRelativeHorizontal(letter: string, numbers: readonly number[], box: Rect): string {
        let output = letter;
        for (let index = 0; index < numbers.length; index++) {
            if (index > 0) output += " ";
            output += `${UnitPathCommand.format(numbers[index] * box.width)}`;
        }
        return output;
    }

    private static emitRelativeVertical(letter: string, numbers: readonly number[], box: Rect): string {
        let output = letter;
        for (let index = 0; index < numbers.length; index++) {
            if (index > 0) output += " ";
            output += `${UnitPathCommand.format(numbers[index] * box.height)}`;
        }
        return output;
    }

    private static emitArc(letter: string, numbers: readonly number[], box: Rect): string {
        let output = letter;
        for (let index = 0; index < numbers.length; index += 7) {
            if (index > 0) output += " ";
            const rx = UnitPathCommand.format(numbers[index] * box.width);
            const ry = UnitPathCommand.format(numbers[index + 1] * box.height);
            const rotation = numbers[index + 2];
            const largeArc = numbers[index + 3];
            const sweep = numbers[index + 4];
            const x = UnitPathCommand.format(box.x + numbers[index + 5] * box.width);
            const y = UnitPathCommand.format(box.y + numbers[index + 6] * box.height);
            output += `${rx} ${ry} ${rotation} ${largeArc} ${sweep} ${x} ${y}`;
        }
        return output;
    }

    private static emitClose(letter: string): string {
        return letter;
    }

    // #endregion
}
