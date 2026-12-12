import { type Spring, SpringMotion } from "@ohm/design";

import { Timed } from "./Timed";

// #region Types

interface SpringPresentation {
    readonly pose: readonly number[];
    readonly velocity: readonly number[];
}

// #endregion

/** A compositor spring that can hand a replacement its current pose and velocity. */
export class SpringAnimation {
    // #region Static Variables

    private static readonly sampleMilliseconds = 4;

    // #endregion

    // #region Variables

    private readonly element: Element;
    private animation: Animation | null = null;
    private frames: readonly (readonly number[])[] = [];
    private step = 0;
    private destination: readonly number[] | null = null;

    // #endregion

    // #region Constructors

    public constructor(element: Element) {
        this.element = element;
    }

    // #endregion

    // #region Actions - Playback

    /** Samples the same linear segments that the compositor interpolates. */
    public sample(): SpringPresentation | null {
        const animation = this.animation;
        if (!animation) return null;
        const time = Math.max(0, Number(animation.currentTime ?? 0));
        const frame = time / this.step;
        if (frame >= this.frames.length - 1) return null;
        const index = Math.min(Math.floor(frame), this.frames.length - 2);
        const from = this.frames[index];
        const to = this.frames[index + 1];
        return {
            pose: from.map((value, channel) => value + (to[channel] - value) * (frame - index)),
            velocity: from.map((value, channel) => ((to[channel] - value) * 1000) / this.step),
        };
    }

    /** Cancels playback after the caller has sampled any pose it needs. */
    public cancel(): void {
        this.animation?.cancel();
        this.animation = null;
    }

    /** Retargets persistent compositor properties from their current position and velocity. */
    public follow(
        timing: Spring | null,
        to: readonly number[],
        keyframe: (pose: readonly number[]) => Keyframe,
        settle: (pose: readonly number[]) => void,
        finished?: () => void,
    ): void {
        const destination = this.destination;
        if (timing && destination?.every((value, index) => value === to[index])) return;
        const current = this.sample();
        this.destination = to;
        settle(to);
        if (!timing || !destination) {
            this.cancel();
            finished?.();
            return;
        }
        this.play(timing, current?.pose ?? destination, to, keyframe, current?.velocity, finished);
    }

    public play(
        timing: Spring,
        from: readonly number[],
        to: readonly number[],
        keyframe: (pose: readonly number[]) => Keyframe,
        velocity: readonly number[] = [],
        finished?: () => void,
    ): void {
        this.cancel();
        if (from.every((value, index) => value === to[index] && !velocity[index])) {
            finished?.();
            return;
        }
        const curves = to.map((value, index) => SpringMotion.travel(timing, value - from[index], velocity[index] ?? 0));
        const duration = Math.max(...curves.map((curve) => curve.duration));
        if (Timed.reducesMotion() || !duration) {
            finished?.();
            return;
        }
        this.install(
            duration,
            (time) => from.map((value, index) => value + curves[index].position(time / 1000)),
            to,
            keyframe,
            finished,
        );
    }

    /** Hands a spring's presentation to a timed curve, preserving the entry velocity during interruption. */
    public playTimed(
        timing: Timed,
        from: readonly number[],
        to: readonly number[],
        keyframe: (pose: readonly number[]) => Keyframe,
        velocity?: readonly number[],
        finished?: () => void,
    ): void {
        this.cancel();
        if (Timed.reducesMotion() || !timing.duration) {
            finished?.();
            return;
        }
        const { duration, easing } = timing;
        const slope = easing(1 / duration) * duration;
        const at = (time: number): readonly number[] => {
            const fraction = time / duration;
            const progress = easing(fraction);
            const pickup = fraction * (1 - fraction) ** 2;
            return from.map((value, index) => {
                const distance = to[index] - value;
                const adjustment = velocity ? ((velocity[index] ?? 0) * duration) / 1000 - slope * distance : 0;
                return value + distance * progress + adjustment * pickup;
            });
        };
        this.install(duration, at, to, keyframe, finished);
    }

    private install(
        duration: number,
        at: (time: number) => readonly number[],
        to: readonly number[],
        keyframe: (pose: readonly number[]) => Keyframe,
        finished?: () => void,
    ): void {
        const steps = Math.ceil(duration / SpringAnimation.sampleMilliseconds);
        this.step = duration / steps;
        this.frames = Array.from({ length: steps + 1 }, (_, index) => (index === steps ? to : at(index * this.step)));
        const keyframes = this.frames.map(keyframe);
        const animation = this.element.animate(keyframes, { duration, fill: "backwards" });
        this.animation = animation;
        animation.onfinish = () => {
            if (this.animation !== animation) return;
            this.animation = null;
            finished?.();
        };
    }

    // #endregion
}
