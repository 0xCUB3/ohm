namespace OhmKernel.Contracts;

/// The fixed words the find bar shows and speaks, apart from what
/// `FindBarStatus` names. Each member's `Text` is its String Catalog key.
public sealed class FindLabel {
    #region Static Variables

    /// The placeholder and accessibility label for the find query field.
    public static readonly FindLabel FindPrompt = new(name: "findPrompt", text: "Find in Page");

    /// The control that steps to the previous match.
    public static readonly FindLabel PreviousMatch = new(name: "previousMatch", text: "Previous Match");

    /// The control that steps to the next match.
    public static readonly FindLabel NextMatch = new(name: "nextMatch", text: "Next Match");

    /// The control that closes the find bar.
    public static readonly FindLabel CloseFind = new(name: "closeFind", text: "Close Find");

    /// The match-position caption with the current ordinal and total.
    public static readonly FindLabel MatchPosition = new(name: "matchPosition", text: "%lld of %lld");

    /// The spoken match position with the current ordinal and total.
    public static readonly FindLabel MatchPositionSpoken = new(name: "matchPositionSpoken", text: "Match %lld of %lld");

    /// Every localized find label, in the order their wire tags count.
    public static IReadOnlyList<FindLabel> All { get; } = [FindPrompt, PreviousMatch, NextMatch, CloseFind, MatchPosition, MatchPositionSpoken];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their String Catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private FindLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static FindLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
