namespace OhmKernel.Contracts;

/// What the selected tab and the selected pin are drawn on: a sheet of
/// Ohm's white paper, as translucent as the person chooses, or a layer of
/// the device's material in its material color, as the Mac's
/// `BrowserSelectedTabStyle`. The device store spells a style as its `Name`,
/// so a name never changes, and a style travels as its index in `All`, so
/// `All` is append-only.
public sealed class SelectedTabStyle {
    #region Static Variables

    /// A sheet of Ohm's white paper with ink text, laid over a pin's site
    /// color.
    public static readonly SelectedTabStyle White = new(name: "white", title: "White", liesOnPaper: true);
    /// A layer of the device's material in its material color, with text in
    /// the scheme that color gives it.
    public static readonly SelectedTabStyle Material = new(name: "material", title: "Material", liesOnPaper: false);

    public static IReadOnlyList<SelectedTabStyle> All { get; } = [White, Material];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the style.
    [Localized]
    public string Title { get; }

    /// Whether the selection is a sheet of paper, whose opacity the person
    /// chooses and whose selected pins may take their color, rather than the
    /// device's material, which sets its own.
    public bool LiesOnPaper { get; }

    #endregion

    #region Constructors

    private SelectedTabStyle(string name, string title, bool liesOnPaper) {
        Name = name;
        Title = title;
        LiesOnPaper = liesOnPaper;
    }

    #endregion

    #region Actions - Lookup

    public static SelectedTabStyle? Named(string? name) => All.FirstOrDefault(style => style.Name == name);

    #endregion
}
