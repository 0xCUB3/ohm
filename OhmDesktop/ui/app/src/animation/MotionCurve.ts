import { CubicBezier } from "./CubicBezier";
import type { Ease } from "./MotionTypes";

/**
 * The timing curves the motion tokens name, as SwiftUI's `.linear`,
 * `.easeIn`, `.easeOut` and `.easeInOut` draw them: each the cubic Bézier
 * CSS draws under the same name.
 */
export class MotionCurve {
    // #region Static Variables

    public static readonly linear = new MotionCurve("linear", new CubicBezier(0, 0, 1, 1));
    public static readonly easeIn = new MotionCurve("easeIn", new CubicBezier(0.42, 0, 1, 1));
    public static readonly easeOut = new MotionCurve("easeOut", new CubicBezier(0, 0, 0.58, 1));
    public static readonly easeInOut = new MotionCurve("easeInOut", new CubicBezier(0.42, 0, 0.58, 1));

    public static readonly all: readonly MotionCurve[] = [
        MotionCurve.linear,
        MotionCurve.easeIn,
        MotionCurve.easeOut,
        MotionCurve.easeInOut,
    ];

    // #endregion

    // #region Variables

    /** The name a token gives the curve. */
    public readonly name: string;

    /** The curve itself. */
    public readonly bezier: CubicBezier;

    // #endregion

    // #region Constructors

    private constructor(name: string, bezier: CubicBezier) {
        this.name = name;
        this.bezier = bezier;
    }

    // #endregion

    // #region Actions - Lookup

    /** The curve named `name`, or ease-in-out, which a token that names no curve moves on. */
    public static named(name: string | undefined): MotionCurve {
        return MotionCurve.all.find((curve) => curve.name === name) ?? MotionCurve.easeInOut;
    }

    /**
     * The curve a token's `ease` asks for: one of these by name, ease-in-out
     * when it names none, or a cubic Bézier through the points it gives.
     */
    public static of(ease: Ease | undefined): CubicBezier {
        return typeof ease === "object" ? new CubicBezier(...ease) : MotionCurve.named(ease).bezier;
    }

    // #endregion
}
