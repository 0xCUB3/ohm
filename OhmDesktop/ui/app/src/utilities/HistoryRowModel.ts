import { type HistoryUtilityRow, OpenTab, type SpaceState, TabPlacement } from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";

/**
 * One visit's row in a Space's History list, as the Mac's
 * `BrowserUtilityListRow` draws a history entry: the core's row, and opening
 * its page in a new tab after the one the window shows in the Space.
 */
export class HistoryRowModel {
    // #region Variables

    public readonly row: HistoryUtilityRow;
    private readonly session: Session;
    private readonly space: SpaceState;

    /** The tab the window shows in the Space, which the visit opens after. */
    private get shownTabId(): string | null {
        const shownTabs = this.session.core.state.windows.get(this.session.windowId)?.shownTabs ?? [];
        return shownTabs.find((shown) => shown.spaceId === this.space.id)?.tabId ?? null;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, space: SpaceState, row: HistoryUtilityRow) {
        this.session = session;
        this.space = space;
        this.row = row;
    }

    // #endregion

    // #region Actions - Opening

    /** Opens the visit's page in a new tab, which shows. A refusal leaves the list as it was. */
    public open(): void {
        void this.session.core
            .send(
                OpenTab({
                    workspaceId: this.session.workspaceId,
                    windowId: this.session.windowId,
                    spaceId: this.space.id,
                    tabId: crypto.randomUUID(),
                    content: { address: this.row.historyEntry.url, view: null, title: null },
                    placement: TabPlacement.current,
                    afterTabId: this.shownTabId,
                    shows: true,
                    placesAsNewTab: false,
                    savesInSavedFolder: false,
                }),
            )
            .catch((error: unknown) => {
                if (!(error instanceof CoreRejection)) throw error;
            });
    }

    // #endregion
}
