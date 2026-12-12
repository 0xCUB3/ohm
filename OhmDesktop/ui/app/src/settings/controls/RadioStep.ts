/** A Windows radio group's forward or backward arrow-key step. */
export class RadioStep {
    // #region Static Variables

    /** The right and down arrows select the next choice. */
    public static readonly forward = new RadioStep(1, ["ArrowRight", "ArrowDown"]);
    /** The left and up arrows select the previous choice. */
    public static readonly backward = new RadioStep(-1, ["ArrowLeft", "ArrowUp"]);
    /** The steps the radio group handles. */
    public static readonly all = [RadioStep.forward, RadioStep.backward];

    // #endregion

    // #region Variables

    /** The signed offset from the focused option. */
    public readonly offset: number;
    private readonly keys: readonly string[];

    // #endregion

    // #region Constructors

    private constructor(offset: number, keys: readonly string[]) {
        this.offset = offset;
        this.keys = keys;
    }

    // #endregion

    // #region Actions - Lookup

    /** Finds the step for a DOM key, if it moves through the group. */
    public static named(key: string): RadioStep | undefined {
        return RadioStep.all.find((step) => step.keys.includes(key));
    }

    // #endregion
}
