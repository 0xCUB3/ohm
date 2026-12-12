// #region Types

/** Where a delayed development session shows its delay, for the snapshot harness to hold answers mid-wait. */
interface AnswerDelayHost {
    ohmAnswerDelay?: AnswerDelay;
}

// #endregion

/**
 * How long the development bridge holds back everything the core sends the
 * interface, as `answerDelay=<milliseconds>` on the interface's address asks:
 * each reply and each batch or command the core pushes arrives that much
 * later, in the order it came, so the gap a query crosses in Ohm's Chromium
 * (two process hops and a turn on the browser's main thread) is visible and
 * testable outside it. Without the flag nothing waits. Ohm's Chromium never
 * runs the development bridge, so the flag has no effect there.
 *
 * A delayed session shows its delay on `globalThis.ohmAnswerDelay`, where
 * the snapshot harness can hold query replies and opt in to holding intent
 * replies, so it can capture a surface while a move is in flight.
 */
export class AnswerDelay {
    // #region Static Variables

    /** The flag on the interface's address that names the delay. */
    private static readonly flag = "answerDelay";

    /** Nothing held back, as the bridge runs without the flag. */
    public static readonly none = new AnswerDelay(0);

    // #endregion

    // #region Variables

    /** How long each reply and push waits, in milliseconds. */
    private readonly milliseconds: number;

    /** The answers held until the harness releases them, in the order they came. */
    private readonly holding: (() => void)[] = [];
    private held = false;
    private holdsIntents = false;

    /** How many answers wait to be released. */
    public get heldAnswers(): number {
        return this.holding.length;
    }

    // #endregion

    // #region Constructors

    private constructor(milliseconds: number) {
        this.milliseconds = milliseconds;
        if (milliseconds > 0) (globalThis as AnswerDelayHost).ohmAnswerDelay = this;
    }

    // #endregion

    // #region Actions - Lookup

    /** The delay the flags of `address`, the interface's query, ask for, or none. */
    public static chosenBy(address: URLSearchParams): AnswerDelay {
        const milliseconds = Number(address.get(AnswerDelay.flag));
        return Number.isFinite(milliseconds) && milliseconds > 0 ? new AnswerDelay(milliseconds) : AnswerDelay.none;
    }

    // #endregion

    // #region Actions - Delivering

    /** `reply`, arriving the delay after the core gave it. */
    public async after<T>(reply: Promise<T>): Promise<T> {
        const value = await reply;
        if (this.milliseconds === 0) return value;
        return new Promise((resolve) => setTimeout(() => resolve(value), this.milliseconds));
    }

    /** A query or intent reply, arriving the delay after the core gave it, or later while held. */
    public async answer<T>(answer: Promise<T>): Promise<T> {
        const value = await this.after(answer);
        if (this.held) await new Promise<void>((resume) => this.holding.push(resume));
        return value;
    }

    /** An intent reply, held only when the snapshot asks to hold intents. */
    public intent<T>(reply: Promise<T>): Promise<T> {
        return this.holdsIntents ? this.answer(reply) : this.after(reply);
    }

    /** Runs `deliver`, which hands on something the core pushed, the delay after it came. */
    public deliver(deliver: () => void): void {
        if (this.milliseconds === 0) {
            deliver();
            return;
        }
        setTimeout(deliver, this.milliseconds);
    }

    // #endregion

    // #region Actions - Holding

    /** Holds query replies and, if requested, intent replies until `release`. */
    public hold(includesIntents = false): void {
        this.held = true;
        this.holdsIntents = includesIntents;
    }

    /** Lets the answers held go, in the order they came. */
    public release(): void {
        this.held = false;
        this.holdsIntents = false;
        for (const resume of this.holding.splice(0)) resume();
    }

    // #endregion
}
