// #region Types

/** What an engine notice says it is, as the Mac's `EngineNoticeKind` does. */
export type ShellNoticeKind = (typeof ShellEngineNoticeKind.all)[number]["name"];

// #endregion

/** The kind of toast `ShowEngineNotice` (`ohm_desktop_host.cc`) forwards to the window. */
export class ShellEngineNoticeKind<Name extends string = string> {
    // #region Static Variables

    /** A copied-link notice. */
    public static readonly link = new ShellEngineNoticeKind("link", "link");

    /** A general confirmation notice. */
    public static readonly confirmation = new ShellEngineNoticeKind("confirmation", "checkmark.circle.fill");

    /** Every engine notice kind the shell forwards. */
    public static readonly all = [ShellEngineNoticeKind.link, ShellEngineNoticeKind.confirmation] as const;

    // #endregion

    // #region Variables

    /** The wire spelling passed by `ohmEngineNotice`. */
    public readonly name: Name;

    /** The symbol the window draws for the notice. */
    public readonly symbol: string;

    // #endregion

    // #region Constructors

    /** Gives the engine’s wire spelling its window notice symbol. */
    private constructor(name: Name, symbol: string) {
        this.name = name;
        this.symbol = symbol;
    }

    // #endregion

    // #region Actions - Lookup

    /** Resolves the engine’s notice kind, falling back to confirmation for an unfamiliar kind. */
    public static named(name: string): ShellEngineNoticeKind {
        return ShellEngineNoticeKind.all.find((kind) => kind.name === name) ?? ShellEngineNoticeKind.confirmation;
    }

    // #endregion
}
