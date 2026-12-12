namespace OhmKernel.Contracts;

/// What a page's current find-in-page search can say, with its compact
/// presentation. Each member travels as its index in `All`, so `All` is
/// append-only.
public sealed class FindBarStatus {
    #region Static Variables

    /// No search is active or showing a result.
    public static readonly FindBarStatus Idle = new(name: "idle", label: null, symbol: null);

    /// A search is in flight and waiting on the engine's final result.
    public static readonly FindBarStatus Searching = new(name: "searching", label: "Searching", symbol: null,
        showsProgress: true);

    /// The search matched text in the page, with or without a known count.
    public static readonly FindBarStatus Found = new(name: "found", label: "Match found",
        symbol: "checkmark.circle.fill", readsAsSuccess: true);

    /// The search completed with zero matches.
    public static readonly FindBarStatus NoMatch = new(name: "noMatch", label: "No match",
        symbol: "exclamationmark.circle.fill", readsAsFailure: true);

    /// The page's engine could not run or refused the search.
    public static readonly FindBarStatus Unavailable = new(name: "unavailable", label: "Find unavailable",
        symbol: "exclamationmark.circle");

    /// Every find status, in the order their wire tags count.
    public static IReadOnlyList<FindBarStatus> All { get; } = [Idle, Searching, Found, NoMatch, Unavailable];

    #endregion

    #region Variables

    /// The status's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English label for this status, which is also its String Catalog key,
    /// or null when idle.
    [Localized]
    public string? Label { get; }

    /// The SF Symbol name for compact status presentation, or null when none.
    public string? Symbol { get; }

    /// Whether the status shows an active progress indicator.
    public bool ShowsProgress { get; }

    /// Whether the status reads as a successful search outcome.
    public bool ReadsAsSuccess { get; }

    /// Whether the status reads as a failed search outcome.
    public bool ReadsAsFailure { get; }

    #endregion

    #region Constructors

    private FindBarStatus(string name, string? label, string? symbol, bool showsProgress = false,
        bool readsAsSuccess = false, bool readsAsFailure = false) {
        Name = name;
        Label = label;
        Symbol = symbol;
        ShowsProgress = showsProgress;
        ReadsAsSuccess = readsAsSuccess;
        ReadsAsFailure = readsAsFailure;
    }

    #endregion

    #region Actions - Lookup

    /// The status `name` spells, or null for one this build does not know.
    public static FindBarStatus? Named(string? name) => All.FirstOrDefault(status => status.Name == name);

    #endregion
}
