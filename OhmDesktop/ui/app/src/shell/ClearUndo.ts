import { messageOfRejection, RestoreClearedTabs, SetupLabel } from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";
import { WindowNotices } from "../WindowNotices";
import { ClearedTabsGoneRejection } from "./ClearedTabsGoneRejection";

// #region Types

/** One offered clear while the window's notice can still take it back once. */
interface OfferedClear {
    readonly spaceId: string;
    readonly clearId: string;
    readonly noticeKey: string;
    takenBack: boolean;
    restoring: boolean;
}

// #endregion

/**
 * Offers to take back a cleared Space's open tabs once from the window's
 * notice, as the Mac's `BrowserRootModel+ClearUndo` does: restoring opens the
 * cleared tabs again through the core and dismisses the notice; a refusal
 * reports why.
 */
export class ClearUndo {
    // #region Static Variables

    private static readonly clearedTabsGone = new ClearedTabsGoneRejection();
    private static readonly noticeMessage = "Tabs Cleared";
    private static readonly noticeSymbol = "archivebox";
    private static readonly actionTitle = "Undo";

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly notices: WindowNotices;

    // #endregion

    // #region Constructors

    /** Creates the clear-undo offerer for the window open over `session`. */
    public constructor(session: Session, notices: WindowNotices = WindowNotices.shared) {
        this.session = session;
        this.notices = notices;
    }

    // #endregion

    // #region Actions - Undo

    /** Posts the Mac's Tabs Cleared notice offering to restore `clearId` in `spaceId` once. */
    public offer(spaceId: string, clearId: string): void {
        const offered: OfferedClear = {
            spaceId,
            clearId,
            noticeKey: `clear-undo-${clearId}`,
            takenBack: false,
            restoring: false,
        };
        this.notices.post({
            message: ClearUndo.noticeMessage,
            symbol: ClearUndo.noticeSymbol,
            key: offered.noticeKey,
            action: {
                title: ClearUndo.actionTitle,
                perform: () => void this.takeBack(offered),
            },
        });
    }

    private async takeBack(offered: OfferedClear): Promise<void> {
        if (offered.takenBack || offered.restoring) return;
        offered.restoring = true;
        const { core, workspaceId, windowId } = this.session;
        try {
            await core.send(
                RestoreClearedTabs({
                    workspaceId,
                    windowId,
                    spaceId: offered.spaceId,
                    clearId: offered.clearId,
                }),
            );
        } catch (error: unknown) {
            const rejection = error instanceof CoreRejection ? error.rejection : null;
            if (rejection && ClearUndo.clearedTabsGone.respond(rejection)) offered.takenBack = true;
            const message = rejection ? messageOfRejection(rejection) : null;
            this.notices.postFailure(message ?? SetupLabel.unexplained.text);
            return;
        } finally {
            offered.restoring = false;
        }
        offered.takenBack = true;
        this.notices.dismiss(offered.noticeKey);
    }

    // #endregion
}
