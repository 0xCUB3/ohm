import { TaskbarDownloads } from "@ohm/contracts";

import { CoreAnswer } from "../core/CoreAnswer.svelte";
import type { Session } from "../Session";

/** The taskbar button follows the same live transfers as BrowserMacDockTile. */
export class WindowTaskbar {
    // #region Variables

    private readonly session: Session;
    private readonly downloads: CoreAnswer<TaskbarDownloads>;

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
        this.downloads = new CoreAnswer(session, () => TaskbarDownloads());
        $effect(() => this.publish());
    }

    // #endregion

    // #region Actions - Downloads

    private publish(): void {
        const progress = this.downloads.current;
        if (!progress) return;
        void this.session.shell?.taskbarProgress(progress.isTransferring, progress.progress).catch(() => undefined);
    }

    // #endregion
}
