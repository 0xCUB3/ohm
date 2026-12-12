/**
 * What a Ohm window shows, as the Mac's `BrowserMacWindowKind`: a browser
 * window over the person's own Spaces, which the core saves for the next
 * launch; the one private browsing window; or a Quick Window, which shows one
 * page of a Space. The shell names it in the interface's address and in
 * `hello` (`WindowKindName` in `ohm_desktop_host.cc`).
 */
export class ShellWindowKind {
    // #region Static Variables

    /** A window over the person's own Spaces, which the core's window stack holds. */
    public static readonly browser = new ShellWindowKind("browser", true);

    /** The one private browsing window. */
    public static readonly private = new ShellWindowKind("private", false);

    /** A Quick Window, showing one page of a Space. */
    public static readonly quick = new ShellWindowKind("quick", false);

    /** Every kind of window the shell opens. */
    /** A disposable window over a borrowed Space. */
    public static readonly blank = new ShellWindowKind("blank", false);

    public static readonly all: readonly ShellWindowKind[] = [
        ShellWindowKind.browser,
        ShellWindowKind.private,
        ShellWindowKind.quick,
        ShellWindowKind.blank,
    ];

    // #endregion

    // #region Variables

    /** The kind's wire spelling. */
    public readonly name: string;

    /**
     * Whether the core knows the window: it is in the window stack the shell
     * reports, takes launches, and holds the engine's own windows.
     */
    public readonly isInWindowStack: boolean;

    // #endregion

    // #region Constructors

    private constructor(name: string, isInWindowStack: boolean) {
        this.name = name;
        this.isInWindowStack = isInWindowStack;
    }

    // #endregion

    // #region Actions - Lookup

    /** The kind the shell named, or a browser window where an engine that predates kinds names none. */
    public static named(name: string | null | undefined): ShellWindowKind {
        return ShellWindowKind.all.find((kind) => kind.name === name) ?? ShellWindowKind.browser;
    }

    // #endregion
}
