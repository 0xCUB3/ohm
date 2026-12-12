import { EngineCommandResponder, type ListEngineExtensions } from "@ohm/contracts";
import type { RegisteredEngine } from "@ohm/core-client";

import type { ExtensionSnapshotFixture } from "./ExtensionSnapshotFixture";

/** Routes extension registry commands to the fixture that owns the profile. */
export class ExtensionSnapshotCommands extends EngineCommandResponder<RegisteredEngine, boolean> {
    // #region Variables

    /** The registry served in this snapshot session. */
    private readonly registry: ExtensionSnapshotFixture;

    // #endregion

    // #region Constructors

    /** Uses the registry that answers this session's extension requests. */
    public constructor(registry: ExtensionSnapshotFixture) {
        super();
        this.registry = registry;
    }

    // #endregion

    // #region Actions - Responding

    /** Answers the registry request and marks it handled. */
    public override listEngineExtensions(command: ListEngineExtensions, engine: RegisteredEngine): true {
        this.registry.listEngineExtensions(command, engine);
        return true;
    }

    // #endregion
}
