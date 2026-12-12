import { SweepExpiredRecords } from "@ohm/contracts";

import type { Session } from "./Session";

/**
 * Applies every Space's tab cleanup and data retention to the running session
 * while this window is in use, as the Mac's `Store+Composition` and
 * `BrowserStore.sweepExpiredBrowsingDataWhileSceneIsActive` do: at launch, as
 * the window becomes active, and every 15 minutes while it stays active.
 * Windows share one session and the core sweeps it at most once a minute, so
 * every active window may ask without duplicating work.
 */
export class RetentionSweep {
    // #region Static Variables

    /**
     * How long an active window waits between sweeps of each Space's tab
     * cleanup and stored-data retention, matching `BrowserStore.expiredDataSweepInterval`.
     * The policies are hour-granular, so a quarter-hour tick keeps up with them.
     */
    private static readonly interval = 15 * 60 * 1000;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private timer = 0;

    // #endregion

    // #region Constructors

    /** Creates the expired-data sweeper for the window open over `session`. */
    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Sweeping

    /** Starts sweeping while this window is active and returns the cleanup callback. */
    public start(): () => void {
        const shell = this.session.shell;
        if (shell) {
            let wasActive = shell.frame.active;
            if (!wasActive) this.sweep();
            this.follow(wasActive);
            const stop = shell.subscribeFrame(() => {
                if (shell.frame.active === wasActive) return;
                wasActive = shell.frame.active;
                this.follow(wasActive);
            });
            return () => {
                stop();
                window.clearInterval(this.timer);
            };
        }

        // In a development browser the page's own focus stands for the window's.
        const focus = (): void => this.follow(true);
        const blur = (): void => this.follow(false);
        const active = document.hasFocus();
        if (!active) this.sweep();
        this.follow(active);
        window.addEventListener("focus", focus);
        window.addEventListener("blur", blur);
        return () => {
            window.removeEventListener("focus", focus);
            window.removeEventListener("blur", blur);
            window.clearInterval(this.timer);
        };
    }

    private follow(active: boolean): void {
        window.clearInterval(this.timer);
        this.timer = 0;
        if (!active) return;
        this.sweep();
        this.timer = window.setInterval(() => this.sweep(), RetentionSweep.interval);
    }

    private sweep(): void {
        void this.session.core.sendQuietly(SweepExpiredRecords({ workspaceId: this.session.workspaceId }));
    }

    // #endregion
}
