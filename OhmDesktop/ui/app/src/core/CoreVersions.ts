import type { CoreState } from "@ohm/core-client";

import type { Session } from "../Session";
import { FollowedStore } from "./FollowedStore";

/**
 * A session's read model and development engine, followed by Svelte.
 * Expressions follow batches that update the model they read. Each session
 * makes this object the first time anything reads either version.
 */
export class CoreVersions {
    // #region Variables

    private readonly session: Session;
    private readonly core: FollowedStore<number>;
    private readonly engine: FollowedStore<number>;

    /** The read model's version, followed when the core updates the model. */
    public get coreVersion(): number {
        return this.core.current;
    }

    /** The development engine's frames' version, followed as the core's is; nothing without that engine. */
    public get engineVersion(): number {
        return this.engine.current;
    }

    /** The read model, after reading its version so the reader follows it. */
    public get state(): CoreState {
        void this.coreVersion;
        return this.session.core.state;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
        this.core = new FollowedStore(
            (listener) =>
                session.core.state.subscribe((_changes, updatedReadModel) => {
                    if (updatedReadModel) listener();
                }),
            () => session.core.state.version,
        );
        this.engine = new FollowedStore(
            (listener) => session.engine?.subscribe(listener) ?? ((): void => {}),
            () => session.engine?.version ?? 0,
        );
    }

    // #endregion
}
