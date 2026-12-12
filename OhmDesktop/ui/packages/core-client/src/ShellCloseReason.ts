/**
 * Why the shell asks a window to close (`CloseReasonName` in
 * `ohm_desktop_host.cc`): the person closed it, by its button, Alt+F4 or
 * the taskbar; Ohm quits with the core's approval; or Ohm quits for an
 * update the core approved. Only a window the person closed still asks before
 * it goes, as the Mac's `BrowserMacQuit` asks no window again once a quit is
 * allowed.
 */
export class ShellCloseReason {
    // #region Static Variables

    /** The person closed the window. */
    public static readonly window = new ShellCloseReason("window", true);

    /** Ohm quits, with the core's approval. */
    public static readonly quit = new ShellCloseReason("quit", false);

    /** Ohm quits for an update the core approved. */
    public static readonly update = new ShellCloseReason("update", false);

    /** Every reason the shell gives. */
    public static readonly all: readonly ShellCloseReason[] = [
        ShellCloseReason.window,
        ShellCloseReason.quit,
        ShellCloseReason.update,
    ];

    // #endregion

    // #region Variables

    /** The reason's wire spelling, which `ohmCloseRequested` carries. */
    public readonly name: string;

    /** Whether the window may still ask the person before it goes. */
    public readonly asksPerson: boolean;

    // #endregion

    // #region Constructors

    private constructor(name: string, asksPerson: boolean) {
        this.name = name;
        this.asksPerson = asksPerson;
    }

    // #endregion

    // #region Actions - Lookup

    /**
     * The reason the shell gave. An engine that predates reasons gives none,
     * and asks only for the person's closes and the quits that follow them.
     */
    public static named(name: string | null | undefined): ShellCloseReason {
        return ShellCloseReason.all.find((reason) => reason.name === name) ?? ShellCloseReason.window;
    }

    // #endregion
}
