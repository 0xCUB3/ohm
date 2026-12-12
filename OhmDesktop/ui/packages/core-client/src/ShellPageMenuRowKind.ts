/**
 * What one of Chromium's rows in a page's context menu is (`KindName` in
 * `ohm_page_menu.cc`): a command, a check or radio choice, a submenu, a
 * separator, or a title.
 */
export class ShellPageMenuRowKind {
    // #region Static Variables

    public static readonly command = new ShellPageMenuRowKind("command", true, false);
    public static readonly check = new ShellPageMenuRowKind("check", true, false);
    public static readonly radio = new ShellPageMenuRowKind("radio", true, false);
    public static readonly submenu = new ShellPageMenuRowKind("submenu", false, false);
    public static readonly separator = new ShellPageMenuRowKind("separator", false, true);
    public static readonly title = new ShellPageMenuRowKind("title", false, false);

    /** Every row kind the shell names. */
    public static readonly all: readonly ShellPageMenuRowKind[] = [
        ShellPageMenuRowKind.command,
        ShellPageMenuRowKind.check,
        ShellPageMenuRowKind.radio,
        ShellPageMenuRowKind.submenu,
        ShellPageMenuRowKind.separator,
        ShellPageMenuRowKind.title,
    ];

    // #endregion

    // #region Variables

    /** The kind's wire spelling. */
    public readonly name: string;

    /** Whether choosing the row runs something in Chromium, which `pageMenu` answers with. */
    public readonly isChoosable: boolean;

    /** Whether the row is the line between two groups of rows. */
    public readonly isSeparator: boolean;

    // #endregion

    // #region Constructors

    private constructor(name: string, isChoosable: boolean, isSeparator: boolean) {
        this.name = name;
        this.isChoosable = isChoosable;
        this.isSeparator = isSeparator;
    }

    // #endregion

    // #region Actions - Lookup

    /** The kind the shell named, or a command for one this interface doesn't know, as the shell treats it. */
    public static named(name: string): ShellPageMenuRowKind {
        return ShellPageMenuRowKind.all.find((kind) => kind.name === name) ?? ShellPageMenuRowKind.command;
    }

    // #endregion
}
