/**
 * How the person asked for a page's context menu, as Chromium tells the shell
 * (`SourceName` in `ohm_page_menu.cc`): with a pointer, with the keyboard
 * (the application key or Shift+F10), by touch, or some other way.
 */
export class ShellMenuSource {
    // #region Static Variables

    public static readonly mouse = new ShellMenuSource("mouse");
    public static readonly keyboard = new ShellMenuSource("keyboard");
    public static readonly touch = new ShellMenuSource("touch");
    public static readonly other = new ShellMenuSource("other");

    /** Every source the shell names. */
    public static readonly all: readonly ShellMenuSource[] = [
        ShellMenuSource.mouse,
        ShellMenuSource.keyboard,
        ShellMenuSource.touch,
        ShellMenuSource.other,
    ];

    // #endregion

    // #region Variables

    /** The source's wire spelling. */
    public readonly name: string;

    // #endregion

    // #region Constructors

    private constructor(name: string) {
        this.name = name;
    }

    // #endregion

    // #region Actions - Lookup

    /** The source the shell named, or `other` for one this interface doesn't know. */
    public static named(name: string): ShellMenuSource {
        return ShellMenuSource.all.find((source) => source.name === name) ?? ShellMenuSource.other;
    }

    // #endregion
}
