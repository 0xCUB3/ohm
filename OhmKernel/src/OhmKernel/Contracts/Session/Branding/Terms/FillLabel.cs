namespace OhmKernel.Contracts;

/// What a color well calls the fill it holds, as the Mac's `OhmColorWell` says it: one color,
/// or a gradient.
public sealed class FillLabel {
    #region Static Variables

    /// One color.
    public static readonly FillLabel Color = new(name: "color", title: "Color");

    /// A gradient of two or three colors.
    public static readonly FillLabel Gradient = new(name: "gradient", title: "Gradient");

    public static IReadOnlyList<FillLabel> All { get; } = [Color, Gradient];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the well says it holds.
    [Localized]
    public string Title { get; }

    #endregion

    #region Constructors

    private FillLabel(string name, string title) {
        Name = name;
        Title = title;
    }

    #endregion

    #region Actions - Lookup

    public static FillLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
