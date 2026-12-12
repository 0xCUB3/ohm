/**
 * A cubic Bézier easing through (0, 0), its two control points, and (1, 1),
 * as CSS's `cubic-bezier()` draws it: for Svelte's transitions and tweens,
 * which ask how far along it stands, and for the compositor, which takes it
 * as CSS.
 */
export class CubicBezier {
    // #region Variables

    private readonly x1: number;
    private readonly y1: number;
    private readonly x2: number;
    private readonly y2: number;

    /** The curve as CSS, for `element.animate` and CSS transitions. */
    public readonly css: string;

    /**
     * How far along it stands at a fraction of its time; a curve whose control
     * points lie on the diagonal is the straight line.
     */
    public readonly easing: (x: number) => number;

    // #endregion

    // #region Constructors

    /** The curve through the control points (`x1`, `y1`) and (`x2`, `y2`). */
    public constructor(x1: number, y1: number, x2: number, y2: number) {
        this.x1 = x1;
        this.y1 = y1;
        this.x2 = x2;
        this.y2 = y2;
        this.css = `cubic-bezier(${[x1, y1, x2, y2].join(", ")})`;
        this.easing = x1 === y1 && x2 === y2 ? (t: number): number => t : (x: number): number => this.solve(x);
    }

    // #endregion

    // #region Actions - Easing

    /** The curve's height where it crosses `x`, found by Newton's method, then by halving where that stalls. */
    private solve(x: number): number {
        if (x <= 0) return 0;
        if (x >= 1) return 1;
        let t = x;
        for (let step = 0; step < 8; step++) {
            const error = this.at(this.x1, this.x2, t) - x;
            const gradient = this.slope(this.x1, this.x2, t);
            if (Math.abs(error) < 1e-6) break;
            if (Math.abs(gradient) < 1e-6) break;
            t -= error / gradient;
        }
        let low = 0;
        let high = 1;
        while (Math.abs(this.at(this.x1, this.x2, t) - x) > 1e-6 && high - low > 1e-7) {
            if (this.at(this.x1, this.x2, t) < x) low = t;
            else high = t;
            t = (low + high) / 2;
        }
        return this.at(this.y1, this.y2, t);
    }

    /** One coordinate of the curve at parameter `t`, from that coordinate's two control values. */
    private at(a: number, b: number, t: number): number {
        return ((1 - 3 * b + 3 * a) * t + (3 * b - 6 * a)) * t * t + 3 * a * t;
    }

    /** How fast that coordinate changes at `t`. */
    private slope(a: number, b: number, t: number): number {
        return 3 * (1 - 3 * b + 3 * a) * t * t + 2 * (3 * b - 6 * a) * t + 3 * a;
    }

    // #endregion
}
