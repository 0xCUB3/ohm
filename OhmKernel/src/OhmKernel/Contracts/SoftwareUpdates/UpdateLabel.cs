namespace OhmKernel.Contracts;

/// The words the software update settings show that belong to no channel,
/// step, command or failure of an update. Each member's `Text` is the Mac's
/// String Catalog key for the same words where the Mac shows them, `%@`
/// standing for a version, so both platforms read one translation. A label
/// travels as its index in `All`, so `All` is append-only.
public sealed class UpdateLabel {
    #region Static Variables

    /// The switch that lets the updater check by itself, as `BrowserSoftwareUpdateSettingsSection` titles it.
    public static readonly UpdateLabel ChecksAutomatically = new(name: "checksAutomatically",
        text: "Check for updates automatically");

    /// The picker of the channel the updater follows.
    public static readonly UpdateLabel Channel = new(name: "channel", text: "Update channel");

    /// The line under a step that has an update in hand, naming its version,
    /// as `BrowserSoftwareUpdateStatusRow.versionLine` writes it.
    public static readonly UpdateLabel Version = new(name: "version", text: "Version %@");

    /// What assistive technologies call the bar or spinner of an update under way.
    public static readonly UpdateLabel Progress = new(name: "progress", text: "Software update progress");

    /// Why a copy of Ohm that was never installed has no updates to follow.
    public static readonly UpdateLabel Uninstalled = new(name: "uninstalled",
        text: "Ohm updates itself once it is installed.");

    /// About's link to the notes for the build that runs.
    public static readonly UpdateLabel ThisReleaseNotes = new(name: "thisReleaseNotes", text: "What's New in Ohm %@");

    /// What assistive technologies call the link to an offered update's notes.
    public static readonly UpdateLabel OpenUpdateReleaseNotes = new(name: "openUpdateReleaseNotes",
        text: "Open the update's release notes");

    public static IReadOnlyList<UpdateLabel> All { get; } = [
        ChecksAutomatically, Channel, Version, Progress, Uninstalled, ThisReleaseNotes, OpenUpdateReleaseNotes
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private UpdateLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    public static UpdateLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
