namespace OhmKernel.Contracts;

/// The words the default browser row shows that belong to no reading or
/// request of it, as the Mac's `BrowserDefaultBrowserSection` shows them.
/// Each member's `Text` is the Mac's String Catalog key for the same words,
/// so both platforms read one translation. A label travels as its index in
/// `All`, so `All` is append-only.
public sealed class DefaultBrowserLabel {
    #region Static Variables

    /// The row's title where no Settings row names it, as Setup's last step shows the row.
    public static readonly DefaultBrowserLabel DefaultBrowser = new(name: "defaultBrowser", text: "Default browser");

    /// The status while a check is out.
    public static readonly DefaultBrowserLabel Checking = new(name: "checking", text: "Checking…");

    /// The button, and what assistive technologies call it, that asks the system again.
    public static readonly DefaultBrowserLabel CheckAgain = new(name: "checkAgain", text: "Check Again");

    public static IReadOnlyList<DefaultBrowserLabel> All { get; } = [DefaultBrowser, Checking, CheckAgain];

    #endregion

    #region Variables

    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized]
    public string Text { get; }

    #endregion

    #region Constructors

    private DefaultBrowserLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    public static DefaultBrowserLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
