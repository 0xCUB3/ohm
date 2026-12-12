import {
    type ArchiveUtilityRow,
    type DownloadUtilityRow,
    type HistoryUtilityRow,
    type SpaceState,
    type UtilityListRow,
    type UtilityListRowVisitor,
    visitUtilityListRow,
} from "@ohm/contracts";

import type { Downloads } from "../Downloads.svelte";
import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import { DownloadRowMenus } from "../shell/DownloadsPanel/DownloadRowMenus";
import ArchiveRow from "./ArchiveRow.svelte";
import { ArchiveRowModel } from "./ArchiveRowModel";
import DownloadListRow from "./DownloadListRow.svelte";
import HistoryRow from "./HistoryRow.svelte";
import { HistoryRowModel } from "./HistoryRowModel";
import { UtilityView } from "./UtilityView";

/**
 * Chooses the component that draws each row of a Space's utility list through
 * the core's `UtilityListRowVisitor`, and hands it its row in its exact type,
 * as the Mac's `BrowserUtilityListRow` draws each kind of item.
 */
export class UtilityRowView implements UtilityListRowVisitor<UtilityView> {
    // #region Variables

    private readonly session: Session;
    private readonly space: SpaceState;
    private readonly downloads: Downloads | null;
    private readonly menus: CoreMenuPresenter;

    // #endregion

    // #region Constructors

    public constructor(session: Session, space: SpaceState, downloads: Downloads | null, menus: CoreMenuPresenter) {
        this.session = session;
        this.space = space;
        this.downloads = downloads;
        this.menus = menus;
    }

    // #endregion

    // #region Actions - Rows

    /** The component that draws `row`, with its props. */
    public of(row: UtilityListRow): UtilityView {
        return visitUtilityListRow(row, this);
    }

    public archiveUtilityRow(row: ArchiveUtilityRow): UtilityView {
        return UtilityView.of(ArchiveRow, { model: new ArchiveRowModel(this.session, this.space, row) });
    }

    public historyUtilityRow(row: HistoryUtilityRow): UtilityView {
        return UtilityView.of(HistoryRow, { model: new HistoryRowModel(this.session, this.space, row) });
    }

    public downloadUtilityRow(row: DownloadUtilityRow): UtilityView {
        return UtilityView.of(DownloadListRow, {
            row,
            downloads: this.downloads,
            menus: new DownloadRowMenus(this.session, this.space, this.menus),
        });
    }

    // #endregion
}
