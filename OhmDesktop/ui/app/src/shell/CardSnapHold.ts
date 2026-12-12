import { FollowedStore } from "../core/FollowedStore";

/**
 * Coordinates when page cards take changes of size at once rather than
 * animating into them. The page's own layout animation stays out of the
 * sidebar's reservation changes until the frame after next once released.
 */
export class CardSnapHold {
    // #region Static Variables

    /** The window's shared snap hold for page cards. */
    public static readonly shared = new CardSnapHold();

    // #endregion

    // #region Variables

    private holds: number;
    private settling: boolean;
    private releases: number;
    private readonly listeners: Set<() => void>;
    private readonly readActive: FollowedStore<boolean>;

    /** Whether the cards take a change of size at once now. */
    public get isSnapping(): boolean {
        return this.readActive.current;
    }

    // #endregion

    // #region Constructors

    /** Creates an unheld card snap tracker. */
    public constructor() {
        this.holds = 0;
        this.settling = false;
        this.releases = 0;
        this.listeners = new Set();
        this.readActive = new FollowedStore(
            (listener) => {
                this.listeners.add(listener);
                return () => this.listeners.delete(listener);
            },
            () => this.holds > 0 || this.settling,
        );
    }

    // #endregion

    // #region Actions - Hold

    /**
     * Has the cards take every change of size at once until the release it
     * returns, and until the frame after next once released, by when the last
     * change has drawn.
     */
    public take(): () => void {
        this.holds += 1;
        if (this.holds === 1 && !this.settling) this.notify();
        let released = false;
        return () => {
            if (released) return;
            released = true;
            this.holds -= 1;
            if (this.holds > 0) return;
            this.settling = true;
            const release = ++this.releases;
            requestAnimationFrame(() =>
                requestAnimationFrame(() => {
                    if (release !== this.releases) return;
                    this.settling = false;
                    if (this.holds === 0) this.notify();
                }),
            );
        };
    }

    private notify(): void {
        for (const listener of this.listeners) listener();
    }

    // #endregion
}
