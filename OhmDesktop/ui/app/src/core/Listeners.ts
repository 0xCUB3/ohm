import { FollowedStore } from "./FollowedStore";

/** A set of listeners and the reader that follows them, for a class that keeps a store of its own. */
export class Listeners {
    // #region Variables

    private readonly listeners: Set<() => void>;

    // #endregion

    // #region Constructors

    public constructor() {
        this.listeners = new Set();
    }

    // #endregion

    // #region Actions - Listening

    /** Adds `listener` until the returned function removes it. */
    public subscribe(listener: () => void): () => void {
        this.listeners.add(listener);
        return () => this.listeners.delete(listener);
    }

    /** Tells every listener the store changed. */
    public notify(): void {
        for (const listener of this.listeners) listener();
    }

    /** A reader of `get()` that follows these listeners. */
    public reader<T>(get: () => T): () => T {
        return FollowedStore.reader((listener) => this.subscribe(listener), get);
    }

    // #endregion
}
