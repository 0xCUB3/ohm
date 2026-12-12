import {
    type DownloadDestination,
    DownloadDestinationChoice,
    DownloadFileMenu,
    DownloadMenuChoice,
    type DownloadRowAction,
    DownloadRowMenu,
    type DownloadState,
    type SpaceState,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";

/**
 * What the download rows of a Space's Downloads list ask the core, as the
 * Mac's `BrowserUtilityDownloadRow` offers it: a row's menu (`DownloadRowMenu`),
 * a finished file's own menu of where it can go (`DownloadFileMenu`), and the
 * choices its buttons make, each sent as the matching menu row's choice, so
 * the core decides what a choice does, as it does for the menus.
 */
export class DownloadRowMenus {
    // #region Variables

    private readonly session: Session;
    private readonly space: SpaceState;
    private readonly menus: CoreMenuPresenter;

    // #endregion

    // #region Constructors

    public constructor(session: Session, space: SpaceState, menus: CoreMenuPresenter) {
        this.session = session;
        this.space = space;
        this.menus = menus;
    }

    // #endregion

    // #region Actions - Menus

    /** The menu of `download`'s row, right-clicked. */
    public openRowMenu(event: MouseEvent, download: DownloadState): void {
        const { workspaceId, windowId } = this.session;
        this.menus.openAt(
            event,
            DownloadRowMenu({ workspaceId, windowId, spaceId: this.space.id, downloadId: download.id }),
        );
    }

    /** Where `download`'s finished file can go, below `anchor`, its button. */
    public openFileMenu(anchor: Element, download: DownloadState): void {
        const { workspaceId, windowId } = this.session;
        this.menus.openBelow(
            anchor,
            DownloadFileMenu({ workspaceId, windowId, spaceId: this.space.id, downloadId: download.id }),
        );
    }

    // #endregion

    // #region Actions - Choosing

    /** Takes `download`'s finished file to `destination`, as its row's button does. */
    public take(download: DownloadState, destination: DownloadDestination): void {
        const { workspaceId } = this.session;
        this.menus.choose(
            DownloadDestinationChoice({ workspaceId, spaceId: this.space.id, downloadId: download.id, destination }),
        );
    }

    /** Does what `action` does to `download`, as its row's button does. */
    public perform(download: DownloadState, action: DownloadRowAction): void {
        const { workspaceId } = this.session;
        this.menus.choose(DownloadMenuChoice({ workspaceId, spaceId: this.space.id, downloadId: download.id, action }));
    }

    // #endregion
}
