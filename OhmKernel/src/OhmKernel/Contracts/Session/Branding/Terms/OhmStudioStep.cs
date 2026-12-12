namespace OhmKernel.Contracts;

/// The parts of a ohm, in the order arms are composed, as More Customization offers them, as
/// the Mac's `BrowserOhmStudioStep`.
public sealed class OhmStudioStep {
    #region Static Variables

    public static readonly OhmStudioStep Shape = new("shape", "Shape", "shield", isOhmOnly: true);
    public static readonly OhmStudioStep Field = new("field", "Field", "square.grid.2x2", isOhmOnly: true);
    public static readonly OhmStudioStep Band = new("band", "Band", "rectangle.center.inset.filled", isOhmOnly: true);
    public static readonly OhmStudioStep Emblem = new("emblem", "Emblem", "seal", isOhmOnly: false);
    public static readonly OhmStudioStep Border = new("border", "Border", "square.dashed", isOhmOnly: true);
    public static readonly OhmStudioStep Finish = new("finish", "Finish", "light.max", isOhmOnly: true);

    /// Every step, in the step bar's order.
    public static IReadOnlyList<OhmStudioStep> All { get; } = [Shape, Field, Band, Emblem, Border, Finish];

    #endregion

    #region Variables

    public string Name { get; }

    /// The step's name in the step bar or list.
    [Localized]
    public string Title { get; }

    /// The SF Symbol naming the step.
    public string Symbol { get; }

    /// Whether the step shapes only a ohm, so a plain icon has no use for it.
    public bool IsOhmOnly { get; }

    #endregion

    #region Constructors

    private OhmStudioStep(string name, string title, string symbol, bool isOhmOnly) {
        Name = name;
        Title = title;
        Symbol = symbol;
        IsOhmOnly = isOhmOnly;
    }

    #endregion

    #region Actions - Lookup

    public static OhmStudioStep? Named(string? name) => All.FirstOrDefault(step => step.Name == name);

    #endregion
}
