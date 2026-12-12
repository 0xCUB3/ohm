namespace OhmKernel.Contracts;

/// The command and presentation state of a live Reader document.
public sealed class ReaderModeState {
    #region Static Variables

    public static readonly ReaderModeState Unavailable = new("unavailable");
    public static readonly ReaderModeState Checking = new("checking");
    public static readonly ReaderModeState Available = new("available", canToggle: true);
    public static readonly ReaderModeState Activating = new("activating");
    public static readonly ReaderModeState Active = new("active", canToggle: true, isActive: true);

    public static IReadOnlyList<ReaderModeState> All { get; } = [Unavailable, Checking, Available, Activating, Active];

    #endregion

    #region Variables

    public string Name { get; }
    public bool CanToggle { get; }
    public bool IsActive { get; }

    /// The address field and menu describe the action the person can take.
    [Localized]
    public string ActionTitle => IsActive ? "Hide Reader" : "Show Reader";

    public string Symbol => IsActive ? "doc.plaintext.fill" : "doc.plaintext";

    [Localized]
    public string SiteControlsTitle => "Reader";

    [Localized]
    public string SiteControlsStatus => IsActive ? "On" : "Off";

    #endregion

    #region Constructors

    private ReaderModeState(string name, bool canToggle = false, bool isActive = false) {
        Name = name;
        CanToggle = canToggle;
        IsActive = isActive;
    }

    #endregion

    #region Actions - Lookup

    public static ReaderModeState? Named(string? name) => All.FirstOrDefault(state => state.Name == name);

    internal static ReaderModeState Of(CommandPageFacts? facts) => facts?.IsReaderModeActive == true
        ? Active
        : facts?.CanToggleReaderMode == true ? Available : Unavailable;

    #endregion
}
