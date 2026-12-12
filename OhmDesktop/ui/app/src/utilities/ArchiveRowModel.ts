import { type ArchiveUtilityRow, RestoreArchivedTab, ShowTab, type SpaceState } from "@ohm/contracts";

import type { Session } from "../Session";

/**
 * One archived tab's row in a Space's Archive list, as the Mac's
 * `BrowserUtilityListRow` draws an archived tab: the core's row, the colour of
 * why the tab was archived, and restoring the tab, which then shows.
 */
export class ArchiveRowModel {
    // #region Variables

    public readonly row: ArchiveUtilityRow;
    public readonly session: Session;
    private readonly space: SpaceState;

    /** The colour of the reason's tone, or the secondary text's when it has none. */
    public get subtitleColor(): string {
        const tone = this.row.subtitleTone;
        return tone ? `var(--status-${tone.name}, var(--fg-secondary))` : "var(--fg-secondary)";
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, space: SpaceState, row: ArchiveUtilityRow) {
        this.session = session;
        this.space = space;
        this.row = row;
    }

    // #endregion

    // #region Actions - Restoring

    /** Brings the tab back into its Space and shows it there. */
    public async restore(): Promise<void> {
        const tabId = this.row.archivedTab.tab.id;
        const restored = await this.session.core
            .send(
                RestoreArchivedTab({
                    workspaceId: this.session.workspaceId,
                    windowId: this.session.windowId,
                    spaceId: this.space.id,
                    tabId,
                }),
            )
            .then(
                () => true,
                () => false,
            );
        if (restored)
            void this.session.core.send(ShowTab({ windowId: this.session.windowId, spaceId: this.space.id, tabId }));
    }

    // #endregion
}
