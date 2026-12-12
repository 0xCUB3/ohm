namespace OhmKernel.Contracts;

/// A locale-formatted byte-size unit convention carried by text-resolving unions.
/// `All` is append-only, since a style travels as its index.
public sealed class ByteSizeStyle {
    #region Static Variables

    public static readonly ByteSizeStyle Decimal = new(name: "decimal", unitBase: 1000, isBinary: false);
    public static readonly ByteSizeStyle Binary = new(name: "binary", unitBase: 1024, isBinary: true);

    public static IReadOnlyList<ByteSizeStyle> All { get; } = [Decimal, Binary];

    #endregion

    #region Variables

    public string Name { get; }
    public int UnitBase { get; }
    public bool IsBinary { get; }

    #endregion

    #region Constructors

    private ByteSizeStyle(string name, int unitBase, bool isBinary) {
        Name = name;
        UnitBase = unitBase;
        IsBinary = isBinary;
    }

    #endregion

    #region Actions - Lookup

    /// The byte-size style with `name`, or null when no style carries it.
    public static ByteSizeStyle? Named(string? name) => All.FirstOrDefault(style => style.Name == name);

    #endregion
}
