import { motion as tokens } from "@ohm/design";

/** The Mac SpacePagerSettlement curve, with a velocity pickup when a running slide is redirected. */
export class CurveSettlement {
    // #region Variables

    public readonly start: number;
    public readonly end: number;
    /** How long the strip takes to settle, in seconds. */
    public readonly duration: number;
    /** The presentation slope a retarget picks up, in pages per second. */
    public readonly inheritedVelocity: number | null;
    private readonly pickup: number;

    // #endregion

    // #region Constructors

    /** Configures the settlement from its start and destination. */
    public constructor(start: number, end: number, releaseSpeed = 0, inheritedVelocity: number | null = null) {
        this.start = start;
        this.end = end;
        this.inheritedVelocity = inheritedVelocity;
        const distance = Math.abs(end - start);
        const pageDuration = tokens.spacePager.duration;
        const resting = pageDuration * Math.max(1, distance);
        this.duration =
            releaseSpeed > 0 && distance > 0
                ? Math.min(resting, Math.max(pageDuration * distance, distance / releaseSpeed))
                : resting;
        const { firstControlX, firstControlY } = tokens.spacePager;
        const curveVelocity = ((end - start) * firstControlY) / (this.duration * firstControlX);
        this.pickup = inheritedVelocity === null ? 0 : inheritedVelocity - curveVelocity;
    }

    // #endregion

    // #region Actions - Sampling

    /** The strip's position after the given elapsed seconds. */
    public position(elapsed: number): number {
        if (elapsed <= 0) return this.start;
        if (elapsed >= this.duration) return this.end;
        const { firstControlY, secondControlY } = tokens.spacePager;
        const parameter = this.parameter(elapsed / this.duration);
        const position = this.start + (this.end - this.start) * this.bezier(parameter, firstControlY, secondControlY);
        const remaining = this.pickupFraction(elapsed);
        return position + this.pickup * elapsed * remaining ** 3;
    }

    /** Carries the old slope into the new curve and joins it with matching slope. */
    private pickupFraction(elapsed: number): number {
        return Math.max(0, 1 - (3 * elapsed) / this.duration);
    }

    private parameter(x: number): number {
        if (x <= 0) return 0;
        const { firstControlX, secondControlX } = tokens.spacePager;
        let low = 0;
        let high = 1;
        for (let index = 0; index < 32; index++) {
            const t = (low + high) / 2;
            if (this.bezier(t, firstControlX, secondControlX) < x) low = t;
            else high = t;
        }
        return (low + high) / 2;
    }

    private bezier(t: number, first: number, second: number): number {
        const u = 1 - t;
        return 3 * u * u * t * first + 3 * u * t * t * second + t * t * t;
    }

    // #endregion
}
