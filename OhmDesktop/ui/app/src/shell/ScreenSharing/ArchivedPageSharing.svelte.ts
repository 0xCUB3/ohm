import { type Change, ChangeResponder, SitePermission, StopMediaCapture, type TabsChanged } from "@ohm/contracts";

import type { Session } from "../../Session";

/** Stops screen sharing when a tab moves to the archive and its page stays loaded. */
export class ArchivedPageSharing extends ChangeResponder {
    // #region Variables

    private readonly session: Session;

    // #endregion

    // #region Constructors

    /** Subscribes to the window's core change batches for its lifetime. */
    public constructor(session: Session) {
        super();
        this.session = session;
        $effect(() => session.core.state.subscribe((batch) => this.handleBatch(batch)));
    }

    // #endregion

    // #region Actions - Changes

    private handleBatch(batch: readonly Change[]): void {
        for (const change of batch) this.respond(change);
    }

    /** A removed tab stops sharing even if its archived page stays loaded. */
    public override tabsChanged(change: TabsChanged): void {
        const { core, workspaceId } = this.session;
        if (change.workspaceId !== workspaceId || change.removed.length === 0) return;
        const removed = new Set(change.removed);
        // Moving a tab also removes it from one Space. It still has an owner
        // if another Space lists it in this batch, including across workspaces.
        for (const workspace of core.state.workspaces.values()) {
            for (const space of workspace.spaces.values()) {
                for (const tab of space.tabs) removed.delete(tab.id);
            }
        }
        if (removed.size === 0) return;
        for (const page of core.state.pages.values()) {
            if (
                page.workspaceId === workspaceId &&
                page.tabId &&
                removed.has(page.tabId) &&
                page.phase.holdsEnginePage
            ) {
                void core
                    .request(StopMediaCapture({ pageId: page.id, permission: SitePermission.screenSharing }))
                    .catch(() => false);
            }
        }
    }

    // #endregion
}
