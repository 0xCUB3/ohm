/**
 * What the element picker's bar asks of the picker running in the page, by
 * the cosmetic bridge's name for it, as the Mac's `BrowserElementPicker.Command`.
 */
export class ElementPickerCommand {
    // #region Static Variables

    /** Shows the last thing hidden again. */
    public static readonly undo = new ElementPickerCommand("undo");
    /** Hides again what was undone last. */
    public static readonly redo = new ElementPickerCommand("redo");
    /** Shows the last thing hidden again, whose rule the core refused. */
    public static readonly refuse = new ElementPickerCommand("refuse");
    /** Stops, showing everything hidden since the picker started again. */
    public static readonly cancel = new ElementPickerCommand("cancel");
    /** Stops, keeping what was hidden. */
    public static readonly done = new ElementPickerCommand("done");

    // #endregion

    // #region Variables

    /** The bridge's name for the command. */
    public readonly name: string;

    // #endregion

    // #region Constructors

    private constructor(name: string) {
        this.name = name;
    }

    // #endregion
}
