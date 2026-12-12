import { PagerPhase } from "./PagerPhase";
import type { PagerFrame, SettleSample, SettleTimeline, Settling } from "./SpacePager";

/** A fixed snapshot of a settle's course and a live reading of its clock. */
export class PagerTimeline implements SettleTimeline {
    // #region Static Variables

    /** Dense enough to preserve the measured curve on high-refresh displays. */
    private static readonly samplesPerSecond = 120;

    // #endregion

    // #region Variables

    /** Names this settle across its leaves. */
    public readonly id: number;

    private readonly frame: PagerFrame;
    private readonly settling: Settling;
    public readonly samples: readonly SettleSample[];

    /** The document time the settle began, or null while it is held. */
    public get began(): number | null {
        return this.settling.began;
    }

    /** The duration of the settle in seconds. */
    public get duration(): number {
        return this.settling.settlement.duration;
    }

    // #endregion

    // #region Constructors

    /** Captures the strip's order and pages when the settle begins. */
    public constructor(id: number, frame: PagerFrame, settling: Settling) {
        this.id = id;
        this.frame = frame;
        this.settling = settling;
        const count = Math.max(1, Math.ceil(this.duration * PagerTimeline.samplesPerSecond));
        const { settlement } = settling;
        const samples = Array.from({ length: count + 1 }, (_, index) =>
            this.sample(index / count, settlement.position((index / count) * this.duration)),
        );
        const velocity = settlement.inheritedVelocity;
        if (velocity !== null) {
            // A subframe sample preserves the incoming slope exactly before
            // the display samples begin turning toward the new destination.
            const offset = 1 / (16 * count);
            samples.splice(1, 0, this.sample(offset, settlement.start + velocity * offset * this.duration));
        }
        this.samples = samples;
    }

    // #endregion

    // #region Actions - Sampling

    /** Reads the same interpolated position the compositor presents between keyframes. */
    public frameAt(elapsed: number): PagerFrame {
        const offset = Math.min(1, Math.max(0, elapsed / this.duration));
        const [lower, upper] = this.interval(offset);
        const fraction = (offset - lower.offset) / (upper.offset - lower.offset);
        const position = lower.frame.position + (upper.frame.position - lower.frame.position) * fraction;
        return { ...lower.frame, position };
    }

    /** Reads the current slope of the compositor's interpolated samples. */
    public velocityAt(elapsed: number): number {
        if (elapsed >= this.duration) return 0;
        const [lower, upper] = this.interval(Math.max(0, elapsed / this.duration));
        return (upper.frame.position - lower.frame.position) / ((upper.offset - lower.offset) * this.duration);
    }

    private sample(offset: number, position: number): SettleSample {
        return { offset, frame: { ...this.frame, phase: PagerPhase.settling, position } };
    }

    private interval(offset: number): readonly [SettleSample, SettleSample] {
        const index = this.samples.findIndex((sample, index) => index > 0 && sample.offset >= offset);
        return [this.samples[index - 1], this.samples[index]];
    }

    // #endregion
}
