import { createSubscriber } from "svelte/reactivity";

/**
 * A store that lives outside Svelte, such as the core's read model or the
 * Space pager, followed by Svelte: reading `current` inside a `$derived`, an
 * `$effect` or a template expression reads the store and runs that
 * expression again whenever the store tells its listeners. Read anywhere
 * else, it answers the value without following it.
 *
 * A store that changes in place keeps its identity, so derive the values
 * read from it, not the store itself: `$derived(store.current.pages.get(id))`
 * follows a page, `$derived(store.current)` never moves.
 */
export class FollowedStore<T> {
    // #region Variables

    private readonly track: () => void;
    private readonly read: () => T;

    /** The store's value, followed where Svelte tracks what it reads. */
    public get current(): T {
        this.track();
        return this.read();
    }

    // #endregion

    // #region Constructors

    /**
     * Follows the store `subscribe` listens to, which tells a listener it
     * changed until the function `subscribe` answers removes it, and whose
     * value `read` answers.
     */
    public constructor(subscribe: (listener: () => void) => () => void, read: () => T) {
        this.track = createSubscriber((update) => subscribe(update));
        this.read = read;
    }

    // #endregion

    // #region Actions - Reading

    /** A reader of the store: calling it reads `current`. */
    public static reader<T>(subscribe: (listener: () => void) => () => void, read: () => T): () => T {
        const store = new FollowedStore(subscribe, read);
        return (): T => store.current;
    }

    // #endregion
}
