namespace OhmKernel.Contracts;

/// What a ohm's custom figure is drawn from. Each kind renders a different primitive on platforms through
/// the generated visitor, sharing the scale proportions declared here.
[HasVisitor]
public sealed class OhmChargeKind {
    #region Types

    /// A figure of each kind is made and drawn from different parts, so the code that makes or draws one switches over the kind.
    public enum Kinds { Heraldic, System, Emoji, Monogram, None }

    #endregion

    #region Static Variables

    /// The drawn box of a bundled heraldic drawing relative to its point size.
    public const double HeraldicArtworkScale = 1.25;

    /// An emoji figure's font size relative to its point size.
    public const double EmojiFontScale = 1.05;

    /// A single-letter monogram's font size relative to its point size.
    public const double SingleLetterScale = 1.15;

    /// A multi-letter monogram's font size relative to its point size.
    public const double MultiLetterScale = 0.92;

    /// The most letters a monogram figure shows.
    private const int MaximumMonogramLength = 2;

    /// A heraldic figure, stored as its symbol's name; one this build cannot name reads as the fallback figure.
    public static readonly OhmChargeKind Heraldic = new(kind: Kinds.Heraldic, name: "heraldic", title: "Heraldry",
        isTinted: true, takesWeight: true, normalize: charge => charge,
        read: (kind, text, _) => new(kind, OhmSymbol.Named(text) ?? OhmSymbol.Fallback),
        write: charge => (charge.Symbol?.Name, null));

    /// A platform symbol identified by its SF Symbol name.
    public static readonly OhmChargeKind System = new(kind: Kinds.System, name: "system", title: "SF Symbol",
        isTinted: true, takesWeight: true,
        normalize: charge => Trimmed(charge) is { Length: > 0 } text ? charge with { Text = text } : Undrawn(),
        read: (kind, text, _) => new(kind, Text: text), write: charge => (charge.Text ?? "", null));

    /// A single emoji grapheme keeping its own colors.
    public static readonly OhmChargeKind Emoji = new(kind: Kinds.Emoji, name: "emoji", title: "Emoji",
        isTinted: false, takesWeight: false,
        normalize: charge => string.IsNullOrEmpty(charge.Text) ? Undrawn()
            : charge with { Text = new global::System.Globalization.StringInfo(charge.Text).SubstringByTextElements(0, 1) },
        read: (kind, text, _) => new(kind, Text: text), write: charge => (charge.Text ?? "", null));

    /// A monogram, stored with its letters and its style, serif unless it says.
    public static readonly OhmChargeKind Monogram = new(kind: Kinds.Monogram, name: "monogram", title: "Monogram",
        isTinted: true, takesWeight: true,
        normalize: charge => Trimmed(charge) is { Length: > 0 } text
            ? charge with { Text = FirstTextElements(text.ToUpperInvariant(), MaximumMonogramLength).ToUpperInvariant() }
            : Undrawn(),
        read: (kind, text, style) => new(kind, Text: text, Style: OhmMonogramStyle.Named(style) ?? OhmMonogramStyle.Serif),
        write: charge => (charge.Text ?? "", (charge.Style ?? OhmMonogramStyle.Serif).Name));

    /// No figure drawn on the ohm.
    public static readonly OhmChargeKind None = new(kind: Kinds.None, name: "none", title: "None",
        isTinted: false, takesWeight: false, normalize: charge => charge,
        read: (kind, _, _) => new(kind), write: _ => (null, null));

    /// Every charge kind, in wire tag order.
    public static IReadOnlyList<OhmChargeKind> All { get; } = [Heraldic, System, Emoji, Monogram, None];

    #endregion

    #region Variables

    /// The member case tag for this charge kind.
    public Kinds Kind { get; }

    /// The stored and wire name of this charge kind.
    public string Name { get; }

    /// The choice's name where a person picks it.
    [Localized]
    public string Title { get; }

    /// Whether the figure is painted in the ohm's emblem color; an emoji keeps its own colors.
    public bool IsTinted { get; }

    /// Whether the figure is drawn in a stroke weight a person can choose.
    public bool TakesWeight { get; }

    /// A figure of this kind as the renderer draws it.
    private readonly Func<OhmCharge, OhmCharge> normalize;

    /// A figure of this kind as stored, from its stored value and style.
    private readonly Func<OhmChargeKind, string, string?, OhmCharge> read;

    /// What a figure of this kind stores: its value and its style, each left out when null.
    private readonly Func<OhmCharge, (string? Value, string? Style)> write;

    #endregion

    #region Constructors

    private OhmChargeKind(Kinds kind, string name, string title, bool isTinted, bool takesWeight,
        Func<OhmCharge, OhmCharge> normalize, Func<OhmChargeKind, string, string?, OhmCharge> read,
        Func<OhmCharge, (string? Value, string? Style)> write) {
        Kind = kind;
        Name = name;
        Title = title;
        IsTinted = isTinted;
        TakesWeight = takesWeight;
        this.normalize = normalize;
        this.read = read;
        this.write = write;
    }

    #endregion

    #region Actions - Lookup

    /// The charge kind with stored name `name`, or null if none matches.
    public static OhmChargeKind? Named(string? name) => All.FirstOrDefault(kind => kind.Name == name);

    #endregion

    #region Actions - Figures

    /// `charge`, a figure of this kind, as the renderer draws it: names and letters trimmed, one emoji,
    /// a monogram of at most two capitals, and nothing drawn in place of an empty one.
    public OhmCharge Normalized(OhmCharge charge) => normalize(charge);

    /// The figure of this kind a stored `value` and `style` hold.
    internal OhmCharge Read(string value, string? style) => read(this, value, style);

    /// What `charge`, a figure of this kind, stores: its value and its style.
    internal (string? Value, string? Style) Written(OhmCharge charge) => write(charge);

    /// No figure, drawn in place of an empty one.
    private static OhmCharge Undrawn() => new(None);

    private static string Trimmed(OhmCharge charge) => charge.Text?.Trim() ?? "";

    private static string FirstTextElements(string text, int count) {
        var elements = new global::System.Globalization.StringInfo(text);
        return elements.LengthInTextElements <= count ? text : elements.SubstringByTextElements(0, count);
    }

    #endregion
}
