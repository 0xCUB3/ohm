import { type Change, ChangeResponder, type TabCopied } from "@ohm/contracts";

/** Collects the source and copy identities that a sidebar drop placed in its workspace. */
export class SidebarLiftCopies extends ChangeResponder {
    // #region Variables

    /** The drop's workspace. */
    private readonly workspaceId: string;

    /** The copied tab identity by its source tab. */
    private readonly copies = new Map<string, string>();

    // #endregion

    // #region Constructors

    /** Tracks copies placed in the workspace that owns the drop. */
    public constructor(workspaceId: string) {
        super();
        this.workspaceId = workspaceId;
    }

    // #endregion

    // #region Actions - Collecting

    /** Reads the copies that the core published after the drop. */
    public collect(changes: readonly Change[]): ReadonlyMap<string, string> {
        for (const change of changes) this.respond(change);
        return this.copies;
    }

    /** Records the new identity when the copied tab belongs to this workspace. */
    public override tabCopied(change: TabCopied): void {
        if (change.workspaceId === this.workspaceId) this.copies.set(change.sourceTabId, change.copyTabId);
    }

    // #endregion
}
