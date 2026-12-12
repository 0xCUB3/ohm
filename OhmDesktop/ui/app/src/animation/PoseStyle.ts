import type { Pose } from "./MotionTypes";

/**
 * The style of an element on its way between a pose and where it rests, as
 * a CSS transition's keyframes take it: its opacity, its transform over the
 * one it rests with, and its blur.
 */
export class PoseStyle {
    // #region Variables

    private readonly pose: Pose;
    private readonly restingOpacity: number;
    private readonly base: string;

    // #endregion

    // #region Constructors

    /** The way from `pose` to an element resting at `restingOpacity` with the transform `base`. */
    public constructor(pose: Pose, restingOpacity: number, base: string) {
        this.pose = pose;
        this.restingOpacity = restingOpacity;
        this.base = base;
    }

    // #endregion

    // #region Actions - Styling

    /** The element's style `t` of the way from the pose to where it rests. */
    public at(t: number): string {
        const pose = this.pose;
        const u = 1 - t;
        const parts: string[] = [];
        if (pose.opacity !== undefined) parts.push(`opacity: ${pose.opacity * u + this.restingOpacity * t}`);
        const moves: string[] = [];
        if (pose.x || pose.y) moves.push(`translate(${(pose.x ?? 0) * u}px, ${(pose.y ?? 0) * u}px)`);
        if (pose.scale !== undefined) moves.push(`scale(${pose.scale * u + t})`);
        if (pose.scaleX !== undefined || pose.scaleY !== undefined) {
            moves.push(`scale(${(pose.scaleX ?? 1) * u + t}, ${(pose.scaleY ?? 1) * u + t})`);
        }
        if (pose.rotate) moves.push(`rotate(${pose.rotate * u}deg)`);
        if (moves.length) parts.push(`transform: ${this.base} ${moves.join(" ")}`);
        if (pose.blur) parts.push(`filter: blur(${pose.blur * u}px)`);
        return parts.join("; ");
    }

    // #endregion
}
