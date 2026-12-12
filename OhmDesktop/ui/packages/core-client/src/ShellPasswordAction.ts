/** A native password action. The shell owns any verification or secret surface. */
export class ShellPasswordAction {
    // #region Static Variables

    public static readonly add = new ShellPasswordAction("add");
    public static readonly edit = new ShellPasswordAction("edit");
    public static readonly reveal = new ShellPasswordAction("reveal");
    public static readonly notes = new ShellPasswordAction("notes");
    public static readonly showCode = new ShellPasswordAction("showCode");
    public static readonly copy = new ShellPasswordAction("copy");
    public static readonly remove = new ShellPasswordAction("remove");
    public static readonly removeUnreadable = new ShellPasswordAction("removeUnreadable");
    public static readonly move = new ShellPasswordAction("move");

    // #endregion

    // #region Variables

    public readonly name: string;

    // #endregion

    // #region Constructors

    private constructor(name: string) {
        this.name = name;
    }

    // #endregion
}
