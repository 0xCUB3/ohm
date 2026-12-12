import { MoveSplitMember, ResizeSplitColumns, WindowCatchUp } from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";
import { WindowNotices } from "../WindowNotices";
import type { SpaceCards } from "./SpaceCards";
import { SplitColumnLayout } from "./SplitColumnLayout";

/** Saves a column resize in the window that drew it, with the exact ordered membership. */
export class WindowSplitColumns {
    // #region Static Variables

    private static readonly refreshNotice = "split-card-order";

    // #endregion

    // #region Variables

    private readonly session: Session;
    private orderConfirmed = true;
    private readingOrder = false;

    /** The window whose page row the sidebar's lift aims into. */
    public get windowId(): string {
        return this.session.windowId;
    }

    // #endregion

    // #region Constructors

    /** Takes the open window that owns the settled shares. */
    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Resizing

    /** Saves a draft if its original members still belong to the split in this window. */
    public async save(groupId: string, members: readonly string[], shares: readonly number[]): Promise<void> {
        const { core, windowId } = this.session;
        await core.sendQuietly(ResizeSplitColumns({ windowId, groupId, shares, expectedMembers: members }));
    }

    // #endregion

    // #region Actions - Reordering

    /** A new drag can measure the row once the core has confirmed its order. */
    public prepareMove(): boolean {
        if (!this.orderConfirmed) void this.catchUp(true);
        return this.orderConfirmed;
    }

    /** Reorders the existing split only while this window still shows the captured members. */
    public async move(spaceId: string, cards: SpaceCards, tabId: string, index: number): Promise<void> {
        if (!this.prepareMove()) return;
        const { core, state, windowId, workspaceId } = this.session;
        const window = state.windows.get(windowId);
        const shown = window?.cards.find((entry) => entry.spaceId === spaceId);
        if (
            window?.shownSpaceId !== spaceId ||
            !shown ||
            shown.splitGroupId !== cards.groupId ||
            !SplitColumnLayout.sameMembers(shown.tabIds, cards.tabIds)
        )
            return;
        // Release the drag even if the window misses the core's reply.
        const signal = AbortSignal.timeout(5000);
        try {
            await core.send(
                MoveSplitMember({
                    workspaceId,
                    spaceId,
                    tabId,
                    index,
                    expectedGroupId: cards.groupId,
                    expectedMembers: cards.tabIds,
                }),
                signal,
            );
        } catch (error) {
            this.orderConfirmed = false;
            void this.catchUp(false);
            if (!signal.aborted && !(error instanceof CoreRejection)) globalThis.reportError(error);
        }
    }

    private async catchUp(announce: boolean): Promise<void> {
        const { core, windowId, workspaceId } = this.session;
        if (this.orderConfirmed || core.state.windows.get(windowId)?.workspaceId !== workspaceId) return;
        const key = WindowSplitColumns.refreshNotice;
        if (announce)
            WindowNotices.shared.post({
                key,
                message: "Refreshing the Split View card order…",
                symbol: "arrow.clockwise",
            });
        if (this.readingOrder) return;
        this.readingOrder = true;
        const signal = AbortSignal.timeout(5000);
        try {
            const { changes } = await core.query(WindowCatchUp({ windowId, workspaceId }), signal);
            if (core.state.windows.get(windowId)?.workspaceId !== workspaceId) return;
            core.state.apply(changes);
            this.orderConfirmed = true;
            WindowNotices.shared.dismiss(key);
        } catch (error) {
            if (core.state.windows.get(windowId)?.workspaceId !== workspaceId) return;
            WindowNotices.shared.post({
                key,
                message: "Ohm couldn’t refresh the card order. Refresh Split View to reorder the cards.",
                symbol: "exclamationmark.triangle.fill",
                announcesFailure: true,
                action: { title: "Refresh", perform: () => void this.catchUp(true) },
            });
            if (!signal.aborted && !(error instanceof CoreRejection)) globalThis.reportError(error);
        } finally {
            this.readingOrder = false;
        }
    }

    // #endregion
}
