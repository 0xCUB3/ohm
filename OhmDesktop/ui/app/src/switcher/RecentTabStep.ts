import type { RecentTabKeyAction } from "./RecentTabKey";
import type { RecentTabPanel } from "./RecentTabPanel.svelte";

/** A key action that moves the highlight in a held recent-tab switcher. */
export class RecentTabStep implements RecentTabKeyAction {
    // #region Static Variables

    /** The preceding card, independent of Shift. */
    public static readonly backward = new RecentTabStep(-1, false);

    /** The following card, independent of Shift. */
    public static readonly forward = new RecentTabStep(1, false);

    /** The following card, or the preceding card while Shift is held. */
    public static readonly tab = new RecentTabStep(1, true);

    // #endregion

    // #region Variables

    private readonly direction: 1 | -1;
    private readonly reversesWithShift: boolean;

    /** If the keys have already been released, the held switcher commits. */
    public readonly commitsOnRelease: boolean;

    // #endregion

    // #region Constructors

    private constructor(direction: 1 | -1, reversesWithShift: boolean) {
        this.direction = direction;
        this.reversesWithShift = reversesWithShift;
        this.commitsOnRelease = true;
    }

    // #endregion

    // #region Actions - Stepping

    /** Moves the highlight in the direction this key takes. */
    public apply(panel: RecentTabPanel, event: KeyboardEvent): void {
        panel.step(this.reversesWithShift && event.shiftKey ? -1 : this.direction);
    }

    // #endregion
}
