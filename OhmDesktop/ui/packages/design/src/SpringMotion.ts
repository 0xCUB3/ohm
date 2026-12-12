// #region Types

/**
 * A spring as SwiftUI describes one: how long it visibly takes and how much
 * it overshoots. Motion's springs take the same two values.
 */
export interface Spring {
    readonly type: "spring";
    readonly visualDuration: number;
    readonly bounce: number;
}

/** A sampled spring as a CSS easing and rounded duration in milliseconds. */
export interface SpringEasing {
    readonly duration: number;
    readonly easing: string;
}

/** A spring as a frame-by-frame position function and settling duration in milliseconds. */
export interface SpringCurve {
    readonly position: (seconds: number) => number;
    /** The change in position per second. */
    readonly velocity: (seconds: number) => number;
    readonly duration: number;
}

// #endregion

/**
 * SwiftUI spring physics rendered for the desktop interface's compositor keyframes
 * and frame-by-frame animations.
 */
export class SpringMotion {
    // #region Static Variables

    private static readonly defaultSettled = 0.002;
    private static readonly minimumDamping = 0.01;
    private static readonly settlingStepSeconds = 0.005;
    private static readonly easingSamples = 40;

    // #endregion

    // #region Variables

    private readonly spring: Spring;
    private readonly settled: number;

    // #endregion

    // #region Constructors

    /** Creates spring physics for `spring` settling within `settled` of rest. */
    public constructor(spring: Spring, settled = SpringMotion.defaultSettled) {
        this.spring = spring;
        this.settled = settled;
    }

    // #endregion

    // #region Actions - Physics

    /**
     * A spring as a CSS easing, for animations the compositor runs from
     * keyframes: SwiftUI's spring of that duration and bounce (its response, and
     * a damping fraction of one less the bounce), sampled into `linear()`, and
     * how long it takes to come within `settled` of rest (a fraction of the way;
     * by default a hair, for what moves). A critically damped spring leaves rest
     * gently and arrives without overshoot, which no cubic-bezier draws.
     */
    public static easing(spring: Spring, settled = SpringMotion.defaultSettled): SpringEasing {
        return new SpringMotion(spring, settled).toEasing();
    }

    /**
     * A spring as a curve, for motion script draws each frame: how far along the
     * way it stands `seconds` after it starts from rest, and how many
     * milliseconds it takes to come within `settled` of rest.
     */
    public static curve(spring: Spring, settled = SpringMotion.defaultSettled): SpringCurve {
        return new SpringMotion(spring, settled).toCurve();
    }

    /** A spring traveling a signed distance with a velocity carried over from a previous run. */
    public static travel(spring: Spring, distance: number, velocity: number): SpringCurve {
        return new SpringMotion(spring).toCurve(distance, velocity);
    }

    /** Samples this spring into a CSS `linear()` easing and rounded duration in milliseconds. */
    public toEasing(): SpringEasing {
        const { position, duration } = this.toCurve();
        const end = duration / 1000;
        const samples = SpringMotion.easingSamples;
        const points = Array.from({ length: samples + 1 }, (_, index) =>
            index === samples ? 1 : position((index / samples) * end),
        );
        return {
            duration: Math.round(duration),
            easing: `linear(${points.map((point) => point.toFixed(4)).join(", ")})`,
        };
    }

    /** Computes this spring's position function and settling duration in milliseconds. */
    public toCurve(distance = 1, initial = 0): SpringCurve {
        const omega = (2 * Math.PI) / this.spring.visualDuration;
        const damping = Math.min(1, Math.max(SpringMotion.minimumDamping, 1 - this.spring.bounce));
        const magnitude = Math.max(Math.abs(distance), Math.abs(initial / omega));
        if (damping >= 1) {
            const rate = omega * distance - initial;
            const position = (time: number): number => distance - (distance + rate * time) * Math.exp(-omega * time);
            const velocity = (time: number): number => (initial + omega * rate * time) * Math.exp(-omega * time);
            let end = this.spring.visualDuration;
            while (
                Math.abs(distance - position(end)) > this.settled * magnitude ||
                (initial !== 0 && Math.abs(velocity(end) / omega) > this.settled * magnitude)
            )
                end += SpringMotion.settlingStepSeconds;
            return { position, velocity, duration: end * 1000 };
        }
        const ringing = omega * Math.sqrt(1 - damping * damping);
        const decay = damping * omega;
        const ratio = (decay * distance - initial) / ringing;
        const position = (time: number): number =>
            distance -
            Math.exp(-decay * time) * (distance * Math.cos(ringing * time) + ratio * Math.sin(ringing * time));
        const velocity = (time: number): number =>
            Math.exp(-decay * time) *
            (initial * Math.cos(ringing * time) + (ringing * distance + decay * ratio) * Math.sin(ringing * time));
        const amplitude = initial === 0 ? 1 : Math.max(1, Math.hypot(distance, ratio) / magnitude);
        const end = Math.log(amplitude / this.settled) / decay;
        return { position, velocity, duration: end * 1000 };
    }

    // #endregion
}
