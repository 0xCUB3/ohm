/** The swipe's claim on a wheel burst, decided by its first movement. */
export class SwipeAxis {
    // #region Static Variables

    /** An input that may still turn into a Space swipe. */
    public static readonly undecided = new SwipeAxis("undecided", true, false);

    /** An input owned by the Space pager. */
    public static readonly horizontal = new SwipeAxis("horizontal", false, true);

    /** An input outside the sidebar or used for vertical scrolling. */
    public static readonly ignored = new SwipeAxis("ignored", false, false);

    /** Every ownership state a burst can enter. */
    public static readonly all = [SwipeAxis.undecided, SwipeAxis.horizontal, SwipeAxis.ignored] as const;

    // #endregion

    // #region Variables

    /** The state's stable name. */
    public readonly name: string;

    /** Whether this burst is still collecting movement to choose an axis. */
    public readonly canChoose: boolean;

    /** Whether the pager consumes this burst's wheel events. */
    public readonly claimsWheel: boolean;

    /** Whether the Space pager can take movement from this burst. */
    public get acceptsMotion(): boolean {
        return this.canChoose || this.claimsWheel;
    }

    // #endregion

    // #region Constructors

    private constructor(name: string, canChoose: boolean, claimsWheel: boolean) {
        this.name = name;
        this.canChoose = canChoose;
        this.claimsWheel = claimsWheel;
    }

    // #endregion

    // #region Actions - Lookup

    /** Finds a claim by its stable name. */
    public static named(name: string): SwipeAxis | undefined {
        return SwipeAxis.all.find((axis) => axis.name === name);
    }

    // #endregion
}
