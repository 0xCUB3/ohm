import type { SettleTimeline, SpacePager } from "./SpacePager";

/** The three poses in which the leaves follow a Space pager. */
export class PagerPhase {
    // #region Static Variables

    /** The selected Space and the unseen, prepared neighbors. */
    public static readonly idle = new PagerPhase("idle", true, false);

    /** The strip directly follows the pointer. */
    public static readonly tracking = new PagerPhase("tracking", false, false);

    /** The leaves can run ahead along the settle on the compositor. */
    public static readonly settling = new PagerPhase("settling", false, true);

    /** The phases the pager can publish. */
    public static readonly all = [PagerPhase.idle, PagerPhase.tracking, PagerPhase.settling] as const;

    // #endregion

    // #region Variables

    /** The phase's stable name. */
    public readonly name: string;

    /** Whether the leaves stand at rest. */
    public readonly isAtRest: boolean;

    private readonly usesCompositor: boolean;

    // #endregion

    // #region Constructors

    private constructor(name: string, isAtRest: boolean, usesCompositor: boolean) {
        this.name = name;
        this.isAtRest = isAtRest;
        this.usesCompositor = usesCompositor;
    }

    // #endregion

    // #region Actions - Following

    /** Finds a phase by its stable name. */
    public static named(name: string): PagerPhase | undefined {
        return PagerPhase.all.find((phase) => phase.name === name);
    }

    /** Gives a leaf the sampled timeline only while the pager settles. */
    public timeline(pager: SpacePager): SettleTimeline | null {
        return this.usesCompositor ? pager.settle : null;
    }

    // #endregion
}
