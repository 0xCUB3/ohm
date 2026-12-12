// #region Types

/** Why an update install did not proceed. */
export type ShellUpdateFailureReason = (typeof ShellUpdateFailure.all)[number]["name"];

// #endregion

/**
 * A failure reason reported by `DesktopUpdates::OutcomeName`
 * (`ohm_desktop_ui.cc`), falling back to `unavailable` for unknown values.
 */
export class ShellUpdateFailure<Name extends string = string> {
    // #region Static Variables

    public static readonly download = new ShellUpdateFailure("download");
    public static readonly length = new ShellUpdateFailure("length");
    public static readonly signature = new ShellUpdateFailure("signature");
    public static readonly launch = new ShellUpdateFailure("launch");
    public static readonly unavailable = new ShellUpdateFailure("unavailable");

    /** Every update-install failure reason the shell reports. */
    public static readonly all = [
        ShellUpdateFailure.download,
        ShellUpdateFailure.length,
        ShellUpdateFailure.signature,
        ShellUpdateFailure.launch,
        ShellUpdateFailure.unavailable,
    ] as const;

    // #endregion

    // #region Variables

    /** The wire reason spelling returned by `DesktopBridge::InstallUpdate`. */
    public readonly name: Name;

    // #endregion

    // #region Constructors

    private constructor(name: Name) {
        this.name = name;
    }

    // #endregion

    // #region Actions - Lookup

    /** Resolves `reason` to its known failure reason name, defaulting to `unavailable`. */
    public static named(reason: string | undefined): ShellUpdateFailureReason {
        return (ShellUpdateFailure.all.find((candidate) => candidate.name === reason) ?? ShellUpdateFailure.unavailable)
            .name;
    }

    // #endregion
}
