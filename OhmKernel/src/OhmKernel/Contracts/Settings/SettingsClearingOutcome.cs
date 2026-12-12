namespace OhmKernel.Contracts;

/// How the last clearing of a Space's browsing data went, as the Mac's
/// `BrowserClearBrowsingDataSection.Outcome` says it beside its button: the
/// words and symbol, and whether everything asked was cleared, which the
/// platform matches against the outcome of its own request. An outcome
/// travels as its index in `All`, so `All` is append-only.
public sealed class SettingsClearingOutcome {
    #region Static Variables

    /// Everything asked was cleared.
    public static readonly SettingsClearingOutcome Cleared = new(name: "cleared", text: "Cleared", symbol: "checkmark", isComplete: true);

    /// Something asked was left, by the core or an engine.
    public static readonly SettingsClearingOutcome Incomplete = new(name: "incomplete", text: "Couldn’t clear everything",
        symbol: "exclamationmark.triangle", isComplete: false);

    public static IReadOnlyList<SettingsClearingOutcome> All { get; } = [Cleared, Incomplete];

    #endregion

    #region Variables

    public string Name { get; }

    /// The words beside the button.
    [Localized]
    public string Text { get; }

    /// The SF Symbol before them.
    public string Symbol { get; }

    /// Whether everything asked was cleared.
    public bool IsComplete { get; }

    #endregion

    #region Constructors

    private SettingsClearingOutcome(string name, string text, string symbol, bool isComplete) {
        Name = name;
        Text = text;
        Symbol = symbol;
        IsComplete = isComplete;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsClearingOutcome? Named(string? name) => All.FirstOrDefault(outcome => outcome.Name == name);

    #endregion
}
