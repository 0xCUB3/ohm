namespace OhmKernel.Contracts;

/// A locale-formatted number or percentage style carried by text-resolving unions.
/// `All` is append-only, since a style travels as its index.
public sealed class NumberTextStyle {
    #region Static Variables

    public static readonly NumberTextStyle WholePercent = new(
        name: "wholePercent",
        isPercent: true,
        maximumFractionDigits: 0,
        jsStyle: "percent");

    public static readonly NumberTextStyle Integer = new(
        name: "integer",
        isPercent: false,
        maximumFractionDigits: 0,
        jsStyle: "decimal");

    public static IReadOnlyList<NumberTextStyle> All { get; } = [WholePercent, Integer];

    #endregion

    #region Variables

    public string Name { get; }
    public bool IsPercent { get; }
    public int MaximumFractionDigits { get; }
    public string JsStyle { get; }

    #endregion

    #region Constructors

    private NumberTextStyle(string name, bool isPercent, int maximumFractionDigits, string jsStyle) {
        Name = name;
        IsPercent = isPercent;
        MaximumFractionDigits = maximumFractionDigits;
        JsStyle = jsStyle;
    }

    #endregion

    #region Actions - Lookup

    /// The number style with `name`, or null when no style carries it.
    public static NumberTextStyle? Named(string? name) => All.FirstOrDefault(style => style.Name == name);

    #endregion
}
