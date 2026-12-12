import { motion } from "@ohm/design";

import { Timed } from "../animation/Timed";

/** The Mac's RecentTabSwitcherHighlight moving between card bounds. */
export class RecentTabHighlight {
    // #region Static Variables

    private static readonly interval = 4;

    // #endregion

    // #region Variables

    private element: HTMLElement | undefined;
    private animation: Animation | undefined;
    private frames: readonly (readonly number[])[] = [];
    private target: readonly number[] = [];

    // #endregion

    // #region Actions - Moving

    /** Retargets the ring at its current position and velocity. */
    public move(element: HTMLElement | undefined, x: number, scale: number): void {
        const target = [x, scale];
        const sameElement = this.element === element;
        const reduced = Timed.reducesMotion();
        if (sameElement && !reduced && this.target.every((value, index) => value === target[index])) return;
        const timing = Timed.of(motion.surface);
        const count = Math.ceil(timing.duration / RecentTabHighlight.interval);
        const previous = sameElement && this.animation ? this.sample(count, this.animation) : null;
        const from = previous?.pose ?? this.target;
        this.animation?.cancel();
        this.animation = undefined;
        this.element = element;
        this.target = target;
        if (!element) return;
        element.style.transform = this.transform(target);
        if (!sameElement || reduced) return;
        this.frames = Array.from({ length: count + 1 }, (_, index) => {
            const t = index / count;
            const fraction = timing.easing(t);
            // The added tangent is zero at both ends and carries the previous
            // velocity into the first frame before the shared easing settles.
            const tangent = t * (1 - t) ** 2;
            return target.map(
                (value, axis) => from[axis] + (value - from[axis]) * fraction + (previous?.speed[axis] ?? 0) * tangent,
            );
        });
        this.animation = element.animate(
            this.frames.map((pose) => ({ transform: this.transform(pose) })),
            { duration: timing.duration, fill: "backwards" },
        );
    }

    private sample(count: number, animation: Animation): { pose: number[]; speed: number[] } | null {
        const duration = Timed.of(motion.surface).duration;
        const elapsed = Math.max(0, Number(animation.currentTime ?? 0));
        if (elapsed >= duration) return null;
        const frame = (elapsed / duration) * count;
        const index = Math.min(count - 1, Math.floor(frame));
        const from = this.frames[index];
        const to = this.frames[index + 1];
        const delta = from.map((value, axis) => to[axis] - value);
        return {
            pose: from.map((value, axis) => value + delta[axis] * (frame - index)),
            speed: delta.map((value) => value * count),
        };
    }

    private transform([x, scale]: readonly number[]): string {
        return `translateX(${x}px) scaleX(${scale})`;
    }

    // #endregion
}
