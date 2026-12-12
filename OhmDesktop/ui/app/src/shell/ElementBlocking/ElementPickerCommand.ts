/**
 * What the element picker's bar asks of the picker running in the page, by
 * the cosmetic bridge's name for it, as the Mac's `BrowserElementPicker.Command`.
 */
export class ElementPickerCommand {
    // #region Static Variables

    /** Chooses the element around the one chosen. */
    public static readonly wider = new ElementPickerCommand("wider");
    /** Goes back to the element inside. */
    public static readonly narrower = new ElementPickerCommand("narrower");
    /** Blocks what is chosen. */
    public static readonly block = new ElementPickerCommand("block");
    /** Stops picking. */
    public static readonly cancel = new ElementPickerCommand("cancel");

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
