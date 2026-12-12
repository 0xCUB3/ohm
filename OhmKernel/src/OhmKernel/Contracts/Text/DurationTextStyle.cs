namespace OhmKernel.Contracts;

/// A locale-formatted duration style carried by text-resolving unions.
/// `All` is append-only, since a style travels as its index.
public sealed class DurationTextStyle {
    #region Static Variables

    public static readonly DurationTextStyle AbbreviatedRemaining = new(
        name: "abbreviatedRemaining",
        maximumUnitCount: 2,
        jsStyle: "short");

    public static IReadOnlyList<DurationTextStyle> All { get; } = [AbbreviatedRemaining];

    #endregion

    #region Variables

    public string Name { get; }
    public int MaximumUnitCount { get; }
    public string JsStyle { get; }

    #endregion

    #region Constructors

    private DurationTextStyle(string name, int maximumUnitCount, string jsStyle) {
        Name = name;
        MaximumUnitCount = maximumUnitCount;
        JsStyle = jsStyle;
    }

    #endregion

    #region Actions - Lookup

    /// The duration style with `name`, or null when no style carries it.
    public static DurationTextStyle? Named(string? name) => All.FirstOrDefault(style => style.Name == name);

    #endregion
}
