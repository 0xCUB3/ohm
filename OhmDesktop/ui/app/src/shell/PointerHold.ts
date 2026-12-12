import { FollowedStore } from "../core/FollowedStore";

/**
 * Tracks active drags that hold the pointer (resizing the sidebar, splitting
 * columns, or lifting sidebar rows). Embedded page surfaces consume pointer
 * events whenever the pointer crosses them, so page cards cover themselves
 * while any hold stands.
 */
export class PointerHold {
    // #region Static Variables

    /** The window's shared pointer hold across sidebar and split drags. */
    public static readonly shared = new PointerHold();

    /** Keeps the floating sidebar visible while an accepted row drop settles. */
    public static readonly sidebarDrop = new PointerHold();

    // #endregion

    // #region Variables

    private holds: number;
    private readonly listeners: Set<() => void>;
    private readonly read: FollowedStore<boolean>;

    /** Whether any drag holds the pointer now. */
    public get isHeld(): boolean {
        return this.read.current;
    }

    // #endregion

    // #region Constructors

    /** Starts with no active pointer holds. */
    public constructor() {
        this.holds = 0;
        this.listeners = new Set();
        this.read = new FollowedStore(
            (listener) => {
                this.listeners.add(listener);
                return () => this.listeners.delete(listener);
            },
            () => this.holds > 0,
        );
    }

    // #endregion

    // #region Actions - Holding

    /** Holds the pointer for one drag and returns the idempotent release. */
    public take(): () => void {
        this.holds++;
        this.notify();
        let released = false;
        return (): void => {
            if (released) return;
            released = true;
            this.holds--;
            this.notify();
        };
    }

    private notify(): void {
        for (const listener of this.listeners) listener();
    }

    // #endregion
}
