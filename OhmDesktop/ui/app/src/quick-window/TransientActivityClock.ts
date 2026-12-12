/**
 * When a Quick Window has gone unused for as long as the person's
 * `QuickWindowArchivePolicy` allows, as the Mac's `BrowserTransientActivityClock`
 * and its archive timer decide: it calls `due`, and the window archives its
 * page and closes. Activity restarts the wait: the window coming into use,
 * its page going somewhere, a Space chosen, the person working its controls.
 * While the window is the one in use it is never due, since what the person
 * does in its page stays the page's.
 */
export class TransientActivityClock {
    // #region Static Variables

    private static readonly millisecondsPerSecond = 1000;

    // #endregion

    // #region Variables

    private readonly due: () => void;
    private timer: ReturnType<typeof setTimeout> | null = null;
    /** How long the window may go unused, in milliseconds, or null to keep it. */
    private lifetime: number | null = null;
    private inUse = false;

    // #endregion

    // #region Constructors

    public constructor(due: () => void) {
        this.due = due;
    }

    // #endregion

    // #region Actions - Activity

    /** Follows the policy's lifetime, in seconds, or none to never archive. */
    public follow(seconds: number | null): void {
        const lifetime = seconds === null ? null : seconds * TransientActivityClock.millisecondsPerSecond;
        if (lifetime === this.lifetime) return;
        this.lifetime = lifetime;
        this.recordActivity();
    }

    /** Whether the window is the one in use, which holds the wait until it no longer is. */
    public use(inUse: boolean): void {
        if (inUse === this.inUse) return;
        this.inUse = inUse;
        this.recordActivity();
    }

    /** Starts the wait again from now. */
    public recordActivity(): void {
        this.stop();
        if (this.inUse || this.lifetime === null) return;
        this.timer = setTimeout(this.due, this.lifetime);
    }

    /** Stops waiting, as a closing window does. */
    public stop(): void {
        if (this.timer !== null) clearTimeout(this.timer);
        this.timer = null;
    }

    // #endregion
}
