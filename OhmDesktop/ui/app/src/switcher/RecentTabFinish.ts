import type { RecentTabKeyAction } from "./RecentTabKey";
import type { RecentTabPanel } from "./RecentTabPanel.svelte";

/** A key action that ends a held recent-tab switcher. */
export class RecentTabFinish implements RecentTabKeyAction {
    // #region Static Variables

    /** Close the panel and leave the shown page alone. */
    public static readonly cancel = new RecentTabFinish(false);

    /** Close the panel and show the highlighted item. */
    public static readonly commit = new RecentTabFinish(true);

    // #endregion

    // #region Variables

    /** Whether to select the highlighted tab, including if the held keys had already been let go. */
    public readonly commitsOnRelease: boolean;

    // #endregion

    // #region Constructors

    private constructor(commits: boolean) {
        this.commitsOnRelease = commits;
    }

    // #endregion

    // #region Actions - Finishing

    /** Ends the hold using this action's selection behavior. */
    public apply(panel: RecentTabPanel): void {
        panel.finish(this.commitsOnRelease);
    }

    // #endregion
}
