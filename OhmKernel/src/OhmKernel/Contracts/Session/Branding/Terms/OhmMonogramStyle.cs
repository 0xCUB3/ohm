namespace OhmKernel.Contracts;

/// The letterforms of a monogram charge. Platforms resolve each style to its typeface through the generated visitor.
[HasVisitor]
public sealed class OhmMonogramStyle {
    #region Types

    /// Each platform chooses each style's typeface, so its renderer switches over the kind.
    public enum Kinds { Serif, Sans }

    #endregion

    #region Static Variables

    /// Traditional serif letterforms.
    public static readonly OhmMonogramStyle Serif = new(kind: Kinds.Serif, name: "serif", title: "Serif",
        drawnSince: OhmVocabulary.Studio);

    /// Clean sans-serif letterforms.
    public static readonly OhmMonogramStyle Sans = new(kind: Kinds.Sans, name: "sans", title: "Sans",
        drawnSince: OhmVocabulary.Studio);

    /// Every monogram style, in wire tag order.
    public static IReadOnlyList<OhmMonogramStyle> All { get; } = [Serif, Sans];

    #endregion

    #region Variables

    /// The member case tag for this monogram style.
    public Kinds Kind { get; }

    /// The stored and wire name of this monogram style.
    public string Name { get; }

    /// The term's name in the Studio.
    [Localized]
    public string Title { get; }

    /// The first vocabulary that draws it.
    public OhmVocabulary DrawnSince { get; }

    #endregion

    #region Constructors

    private OhmMonogramStyle(Kinds kind, string name, string title, OhmVocabulary drawnSince) {
        Kind = kind;
        Name = name;
        Title = title;
        DrawnSince = drawnSince;
    }

    #endregion

    #region Actions - Lookup

    /// The monogram style with stored name `name`, or null if none matches.
    public static OhmMonogramStyle? Named(string? name) => All.FirstOrDefault(monogramStyle => monogramStyle.Name == name);

    #endregion
}
