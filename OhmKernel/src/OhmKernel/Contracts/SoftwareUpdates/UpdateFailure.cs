namespace OhmKernel.Contracts;

/// Why an installed Ohm's update check or install did not go through, with
/// what the settings say under Update Check Failed. Each member's `Name` is
/// the spelling the Windows updater reports its outcome by
/// (`ohm_desktop_updates.cc`'s `OutcomeName`), so the reason decodes once
/// where the updater answers. A failure travels as its index in `All`, so
/// `All` is append-only.
public sealed class UpdateFailure {
    #region Static Variables

    /// The feed did not arrive, or was not a feed.
    public static readonly UpdateFailure Unreachable = new(name: "unreachable",
        message: "Ohm couldn't reach its updates. Check your connection, then try again.");

    /// The installer did not download.
    public static readonly UpdateFailure Download = new(name: "download",
        message: "The update couldn't be downloaded. Try again later.");

    /// The installer arrived at another length than the feed said.
    public static readonly UpdateFailure Length = new(name: "length",
        message: "The update didn't arrive whole, so Ohm didn't install it.");

    /// The installer does not carry the signature of the key Ohm's releases are signed with.
    public static readonly UpdateFailure Signature = new(name: "signature",
        message: "The update isn't signed by Ohm's releases, so Ohm didn't install it.");

    /// The checked installer would not start.
    public static readonly UpdateFailure Launch = new(name: "launch", message: "The update's installer couldn't start.");

    /// This copy of Ohm has no updater to install with, or one already installing.
    public static readonly UpdateFailure Unavailable = new(name: "unavailable",
        message: "This copy of Ohm can't install updates.");

    public static IReadOnlyList<UpdateFailure> All { get; } = [Unreachable, Download, Length, Signature, Launch, Unavailable];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the settings say under the failed step.
    [Localized]
    public string Message { get; }

    #endregion

    #region Constructors

    private UpdateFailure(string name, string message) {
        Name = name;
        Message = message;
    }

    #endregion

    #region Actions - Lookup

    public static UpdateFailure? Named(string? name) => All.FirstOrDefault(failure => failure.Name == name);

    #endregion
}
