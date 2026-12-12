import { type Change, ChangeResponder, type WorkspaceOpened } from "@ohm/contracts";

/** Reads the opened workspace and its session from the core's launch changes. */
export class OpenedWorkspace extends ChangeResponder<void, WorkspaceOpened> {
    // #region Actions - Reading

    /** Takes the first workspace the core opened in this batch. */
    public firstIn(changes: readonly Change[]): WorkspaceOpened | undefined {
        for (const change of changes) {
            const opened = this.respond(change);
            if (opened) return opened;
        }
        return undefined;
    }

    /** Returns the workspace named by the opening change. */
    public override workspaceOpened(change: WorkspaceOpened): WorkspaceOpened {
        return change;
    }

    // #endregion
}
