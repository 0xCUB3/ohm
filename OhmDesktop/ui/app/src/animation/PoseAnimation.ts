import type { Pose, Timing } from "./MotionTypes";
import { Timed } from "./Timed";

/**
 * An element that stays while its look changes, moved from one pose to
 * another on the compositor, as Motion's `animate` did when its target
 * moved. Its keyframes carry only what either pose changes: opacity, the
 * transform, the blur.
 */
export class PoseAnimation {
    // #region Variables

    private readonly fades: boolean;
    private readonly moves: boolean;
    private readonly blurs: boolean;

    // #endregion

    // #region Constructors

    private constructor(from: Pose, to: Pose) {
        this.fades = from.opacity !== undefined || to.opacity !== undefined;
        this.moves = this.transforms(from) || this.transforms(to);
        this.blurs = Boolean(from.blur || to.blur);
    }

    // #endregion

    // #region Actions - Animating

    /** Animates `element` from `from` to `to` on `timing`, answering the running animation. */
    public static play(element: Element, from: Pose, to: Pose, timing: Timing): Animation {
        const { duration, delay, css } = Timed.of(timing);
        const frames = new PoseAnimation(from, to);
        return element.animate([frames.keyframe(from), frames.keyframe(to)], {
            duration: Timed.reducesMotion() ? 0 : duration,
            delay,
            easing: css,
            fill: "both",
        });
    }

    /** `pose` as a keyframe of what this animation changes. */
    private keyframe(pose: Pose): Keyframe {
        const frame: Keyframe = {};
        if (this.fades) frame.opacity = pose.opacity ?? 1;
        if (this.moves) {
            const scaleX = (pose.scaleX ?? 1) * (pose.scale ?? 1);
            const scaleY = (pose.scaleY ?? 1) * (pose.scale ?? 1);
            frame.transform = `translate(${pose.x ?? 0}px, ${pose.y ?? 0}px) scale(${scaleX}, ${scaleY}) rotate(${pose.rotate ?? 0}deg)`;
        }
        if (this.blurs) frame.filter = `blur(${pose.blur ?? 0}px)`;
        return frame;
    }

    /** Whether `pose` moves, turns or scales the element. */
    private transforms(pose: Pose): boolean {
        return Boolean(
            pose.x ||
            pose.y ||
            pose.scale !== undefined ||
            pose.scaleX !== undefined ||
            pose.scaleY !== undefined ||
            pose.rotate,
        );
    }

    // #endregion
}
