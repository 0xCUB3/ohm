/**
 * How long the development bridge holds back everything the core sends the
 * interface, as `answerDelay=<milliseconds>` on the interface's address asks:
 * each reply and each batch or command the core pushes arrives that much
 * later, in the order it came, so the gap a query crosses in Ohm's Chromium
 * (two process hops and a turn on the browser's main thread) is visible and
 * testable outside it. Without the flag nothing waits. Ohm's Chromium never
 * runs the development bridge, so the flag has no effect there.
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

    // #endregion

    // #region Constructors

    private constructor(milliseconds: number) {
        this.milliseconds = milliseconds;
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

    /** Runs `deliver`, which hands on something the core pushed, the delay after it came. */
    public deliver(deliver: () => void): void {
        if (this.milliseconds === 0) {
            deliver();
            return;
        }
        setTimeout(deliver, this.milliseconds);
    }

    // #endregion
}
