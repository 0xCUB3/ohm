// #region Types

/** What the interface asks of its window (`DesktopBridge::Answer` `"window"`). */
export type ShellWindowAction = (typeof ShellWindowCommand.actions)[number]["name"];

// #endregion

/**
 * A window operation handled by `DesktopBridge::Answer` (`"window"`): the
 * parameterless actions exposed as `ShellWindowAction`, the saved-window
 * operations (`adopt`, `open`, `focus`), the windows of other kinds
 * (`private`, `quick`), and the ones that hold a close or arrange windows.
 */
export class ShellWindowCommand<Name extends string = string> {
    // #region Static Variables

    public static readonly minimize = new ShellWindowCommand("minimize");
    public static readonly maximize = new ShellWindowCommand("maximize");
    public static readonly openNew = new ShellWindowCommand("new");
    /** Asks the window to close, as Alt+F4 does; the interface hears `onCloseRequested`. */
    public static readonly requestClose = new ShellWindowCommand("requestClose");
    /** Closes the window once the interface has told the core. */
    public static readonly close = new ShellWindowCommand("close");
    public static readonly adopt = new ShellWindowCommand("adopt");
    public static readonly reopen = new ShellWindowCommand("open");
    public static readonly browserStack = new ShellWindowCommand("browserStack");
    public static readonly deferredLaunch = new ShellWindowCommand("deferredLaunch");
    public static readonly finishDeferredLaunch = new ShellWindowCommand("finishDeferredLaunch");
    public static readonly showDeferredBrowser = new ShellWindowCommand("showDeferredBrowser");
    public static readonly focus = new ShellWindowCommand("focus");
    /** Opens a blank window over a disposable workspace that borrows a Space and its profile. */
    public static readonly openBlank = new ShellWindowCommand("blank");
    public static readonly material = new ShellWindowCommand("windowMaterial");
    public static readonly linkPullPreference = new ShellWindowCommand("linkPullPreference");
    public static readonly locateTabDrop = new ShellWindowCommand("locateTabDrop");
    public static readonly openTabDrop = new ShellWindowCommand("openTabDrop");
    public static readonly discardTabDrop = new ShellWindowCommand("discardTabDrop");
    /** Brings the one private window forward, or opens it, with an address to open when given one. */
    public static readonly openPrivate = new ShellWindowCommand("private");
    /** Opens a Quick Window for the interface's description of what it shows. */
    public static readonly openQuick = new ShellWindowCommand("quick");
    /** Holds a close the interface asks the person about. */
    public static readonly holdClose = new ShellWindowCommand("holdClose");
    /** Keeps the window open after a held close, and Ohm with it. */
    public static readonly cancelClose = new ShellWindowCommand("cancelClose");
    /** Enters or leaves full screen, answering which. */
    public static readonly fullscreen = new ShellWindowCommand("fullscreen");
    /** Ends the page's exclusive fullscreen in this window. */
    public static readonly exitPageFullscreen = new ShellWindowCommand("exitPageFullscreen");
    /** Brings every Ohm window in front of other apps' windows, this one on top. */
    public static readonly bringAllToFront = new ShellWindowCommand("bringAllToFront");

    /** The parameterless window actions accepted by `ShellTransport.window`. */
    public static readonly actions = [
        ShellWindowCommand.minimize,
        ShellWindowCommand.maximize,
        ShellWindowCommand.openNew,
        ShellWindowCommand.requestClose,
        ShellWindowCommand.close,
        ShellWindowCommand.exitPageFullscreen,
    ] as const;

    /** Every window command the shell bridge understands. */
    public static readonly all: readonly ShellWindowCommand[] = [
        ...ShellWindowCommand.actions,
        ShellWindowCommand.adopt,
        ShellWindowCommand.reopen,
        ShellWindowCommand.browserStack,
        ShellWindowCommand.deferredLaunch,
        ShellWindowCommand.finishDeferredLaunch,
        ShellWindowCommand.showDeferredBrowser,
        ShellWindowCommand.focus,
        ShellWindowCommand.openBlank,
        ShellWindowCommand.material,
        ShellWindowCommand.linkPullPreference,
        ShellWindowCommand.locateTabDrop,
        ShellWindowCommand.openTabDrop,
        ShellWindowCommand.discardTabDrop,
        ShellWindowCommand.openPrivate,
        ShellWindowCommand.openQuick,
        ShellWindowCommand.holdClose,
        ShellWindowCommand.cancelClose,
        ShellWindowCommand.fullscreen,
        ShellWindowCommand.bringAllToFront,
    ];

    // #endregion

    // #region Variables

    /** The wire spelling sent to `DesktopBridge::Answer` under `"window"`. */
    public readonly name: Name;

    // #endregion

    // #region Constructors

    private constructor(name: Name) {
        this.name = name;
    }

    // #endregion
}
