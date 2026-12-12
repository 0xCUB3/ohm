import {
    DeleteProfileData,
    FinishDeletingSpace,
    type Intent,
    ReleasePage,
    type SpaceDeletionState,
} from "@ohm/contracts";

import type { Session } from "../Session";
import { SiteDataAnswers } from "../shell/SiteDataAnswers";
import { TabIconStore } from "../TabIconStore";

/**
 * Finishes Space deletions the core has recorded in `SessionState.SpaceDeletions`,
 * matching the Mac's `BrowserStore.deleteSpace` and `resumePendingSpaceDeletions`:
 * releases pages, forgets tab icons, asks every engine to erase each profile in
 * `deletion.erasing`, and sends `FinishDeletingSpace`. Windows keeps no passwords
 * of its own, so none are copied or erased.
 */
export class SpaceErasure {
    // #region Variables

    private readonly session: Session;
    private readonly active = new Map<string, Promise<void>>();

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Erasing

    /**
     * Finishes each Space deletion a previous launch began, once each; one
     * that fails waits for the next launch.
     */
    public async finishAll(): Promise<void> {
        const attempted = new Set<string>();
        for (;;) {
            const pending = this.pendingDeletions().find(
                (entry) => !attempted.has(entry.spaceId) && !this.active.has(entry.spaceId),
            );
            if (!pending) return;
            attempted.add(pending.spaceId);
            await this.finish(pending).catch(() => undefined);
        }
    }

    /**
     * Sends `intent` (which records one or more pending deletions in the core),
     * then erases data and finishes each recorded deletion in order. Throws why
     * a step failed so the caller can tell the person.
     */
    public async finishAfter(intent: Intent): Promise<void> {
        await this.session.core.send(intent);
        const attempted = new Set<string>();
        for (;;) {
            const pending = this.pendingDeletions().find((entry) => !attempted.has(entry.spaceId));
            if (!pending) return;
            attempted.add(pending.spaceId);
            await this.finish(pending);
        }
    }

    /** Runs the erasure for `entry`, waiting on an in-flight run for the same Space instead of starting twice. */
    private finish(entry: SpaceDeletionState): Promise<void> {
        const running = this.active.get(entry.spaceId);
        if (running) return running;
        const promise = this.eraseAndFinish(entry).finally(() => this.active.delete(entry.spaceId));
        this.active.set(entry.spaceId, promise);
        return promise;
    }

    private async eraseAndFinish(entry: SpaceDeletionState): Promise<void> {
        const { core, workspaceId, windowId } = this.session;
        const workspace = core.state.workspaces.get(workspaceId);
        const tabIds = workspace?.spaces.get(entry.spaceId)?.tabs.map((tab) => tab.id) ?? [];
        await this.releasePages(entry);
        void TabIconStore.shared.forget(tabIds);
        const ephemeral = workspace?.kind.isPrivate ?? false;
        for (const profileId of entry.erasing) {
            const requestId = crypto.randomUUID();
            await core.send(DeleteProfileData({ requestId, profileId, ephemeral }));
            if (!(await new SiteDataAnswers(core).deletion(requestId)))
                throw new Error("Ohm couldn’t erase this Space’s browser data.");
        }
        await core.send(FinishDeletingSpace({ workspaceId, windowId, spaceId: entry.spaceId, operationId: entry.id }));
    }

    private async releasePages(entry: SpaceDeletionState): Promise<void> {
        const erasing = new Set(entry.erasing);
        const spaces = this.session.core.state.workspaces.get(this.session.workspaceId)?.spaces;
        for (const page of [...this.session.core.state.pages.values()]) {
            const profileId = spaces?.get(page.spaceId)?.profileId;
            if (page.spaceId !== entry.spaceId && !(profileId && erasing.has(profileId))) continue;
            await this.session.core.send(ReleasePage({ pageId: page.id, keepsState: false })).catch(() => undefined);
        }
    }

    private pendingDeletions(): readonly SpaceDeletionState[] {
        return this.session.core.state.workspaces.get(this.session.workspaceId)?.spaceDeletions ?? [];
    }

    // #endregion
}
