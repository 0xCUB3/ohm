namespace OhmKernel.Contracts;

/// What a person can ask of an installed Ohm's updater from a step of its
/// update, with the button's words, as the Mac's software update settings
/// offer them. Each platform performs every member through its visitor, so a
/// member added here fails to compile until each updater can do it. A
/// command travels as its index in `All`, so `All` is append-only.
[HasVisitor]
public sealed class UpdateCommand {
    #region Static Variables

    /// Asks the feed whether a newer build is out: the settings' own button
    /// while no step shows (`UpdateStep.ShowsStatus`).
    public static readonly UpdateCommand Check = new(name: "check", title: "Check for Updates…");

    /// Downloads the offered build, checks it and installs it.
    public static readonly UpdateCommand Install = new(name: "install", title: "Download and Install");

    /// Puts a settled outcome away.
    public static readonly UpdateCommand Dismiss = new(name: "dismiss", title: "Dismiss");

    public static IReadOnlyList<UpdateCommand> All { get; } = [Check, Install, Dismiss];

    #endregion

    #region Variables

    public string Name { get; }

    /// The button's words.
    [Localized]
    public string Title { get; }

    #endregion

    #region Constructors

    private UpdateCommand(string name, string title) {
        Name = name;
        Title = title;
    }

    #endregion

    #region Actions - Lookup

    public static UpdateCommand? Named(string? name) => All.FirstOrDefault(command => command.Name == name);

    #endregion
}
