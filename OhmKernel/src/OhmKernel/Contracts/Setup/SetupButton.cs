namespace OhmKernel.Contracts;

/// A button of Setup's walk: what it says, the symbol it shows where it has
/// one, and the identifier tests and accessibility find it by. A button
/// travels as its index in `All`, so `All` is append-only.
public sealed class SetupButton {
    #region Static Variables

    /// Advancing to the next step of Setup's walk.
    public static readonly SetupButton Continue = new(name: "continue", title: "Continue", symbol: null,
        accessibilityIdentifier: "setup-continue");
    /// Back up from a page under a step to the step's own page.
    public static readonly SetupButton Done = new(name: "done", title: "Done", symbol: null, accessibilityIdentifier: "setup-done");
    /// Finishing setup from its last step.
    public static readonly SetupButton StartBrowsing = new(name: "startBrowsing", title: "Start Browsing", symbol: null,
        accessibilityIdentifier: "setup-start-browsing");
    /// Stepping back toward the welcome.
    public static readonly SetupButton Back = new(name: "back", title: "Back", symbol: "chevron.left", accessibilityIdentifier: "setup-back");
    /// Leaving setup from its welcome without finishing.
    public static readonly SetupButton Cancel = new(name: "cancel", title: "Cancel", symbol: null, accessibilityIdentifier: "setup-cancel");

    /// Every button offered in Setup's walk.
    public static IReadOnlyList<SetupButton> All { get; } = [Continue, Done, StartBrowsing, Back, Cancel];

    #endregion

    #region Variables

    /// The button's stable spelling, used for lookup.
    public string Name { get; }

    /// The localized label shown on the button.
    [Localized]
    public string Title { get; }

    /// The SF Symbol beside the title, or null for a title alone.
    public string? Symbol { get; }

    /// The accessibility identifier UI and tests locate the button by.
    public string AccessibilityIdentifier { get; }

    #endregion

    #region Constructors

    private SetupButton(string name, string title, string? symbol, string accessibilityIdentifier) {
        Name = name;
        Title = title;
        Symbol = symbol;
        AccessibilityIdentifier = accessibilityIdentifier;
    }

    #endregion

    #region Actions - Lookup

    /// The button with spelling `name`, or null when none matches.
    public static SetupButton? Named(string? name) => All.FirstOrDefault(button => button.Name == name);

    #endregion
}
