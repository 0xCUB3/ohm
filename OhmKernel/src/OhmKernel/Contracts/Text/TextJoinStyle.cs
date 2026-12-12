namespace OhmKernel.Contracts;

/// How a joined text case combines multiple localized parts without core
/// English concatenation. `All` is append-only, since a style travels as its
/// index.
public sealed class TextJoinStyle {
    #region Static Variables

    public static readonly TextJoinStyle Comma = new(name: "comma", separatorFormat: "%@, %@", isConjunction: false);
    public static readonly TextJoinStyle MiddleDot = new(name: "middleDot", separatorFormat: "%@ · %@", isConjunction: false);
    public static readonly TextJoinStyle Conjunction = new(name: "conjunction", separatorFormat: null, isConjunction: true);

    public static IReadOnlyList<TextJoinStyle> All { get; } = [Comma, MiddleDot, Conjunction];

    #endregion

    #region Variables

    public string Name { get; }

    /// The pairwise localized separator template (`%@, %@` or `%@ · %@`), or
    /// null when the platform's list conjunction formatter joins the parts.
    [Localized(AllowsFormat = true)]
    public string? SeparatorFormat { get; }

    public bool IsConjunction { get; }

    #endregion

    #region Constructors

    private TextJoinStyle(string name, string? separatorFormat, bool isConjunction) {
        Name = name;
        SeparatorFormat = separatorFormat;
        IsConjunction = isConjunction;
    }

    #endregion

    #region Actions - Lookup

    /// The join style with `name`, or null when no style carries it.
    public static TextJoinStyle? Named(string? name) => All.FirstOrDefault(style => style.Name == name);

    #endregion
}
