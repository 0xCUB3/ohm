/**
 * Which check, install or choice of channel of the updates is the current
 * one, as an answer arriving after an await must ask before it applies
 * anything: each begins a turn, and a turn begun later makes every earlier
 * one stale, so an older answer never overwrites a newer result and a
 * withdrawn install never reaches the shell.
 */
export class UpdateTurns {
    // #region Variables

    private latest: number;

    // #endregion

    // #region Constructors

    public constructor() {
        this.latest = 0;
    }

    // #endregion

    // #region Actions - Turns

    /** Begins a turn, which every earlier turn gives way to, and answers it. */
    public begin(): number {
        this.latest += 1;
        return this.latest;
    }

    /** Whether `turn` is still the current one: no turn has begun since it did. */
    public holds(turn: number): boolean {
        return turn === this.latest;
    }

    // #endregion
}
