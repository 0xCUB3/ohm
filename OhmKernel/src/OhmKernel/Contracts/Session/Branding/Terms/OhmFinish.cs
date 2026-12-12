namespace OhmKernel.Contracts;

/// The surface a ohm is rendered with. Each non-flat finish declares the gradient stops that light the plate.
public sealed class OhmFinish {
    #region Types

    /// Each platform paints each finish, so its renderer switches over the kind.
    public enum Kinds { Flat, Sheen, Embossed }

    #endregion

    #region Static Variables

    /// An unlit flat surface with no finish gradient.
    public static readonly OhmFinish Flat = new(kind: Kinds.Flat, name: "flat", title: "Flat",
        drawnSince: OhmVocabulary.Baseline);

    /// A directional specular sheen oriented along the ohm's sheen angle.
    public static readonly OhmFinish Sheen = new(kind: Kinds.Sheen, name: "sheen", title: "Sheen",
        drawnSince: OhmVocabulary.Studio, hasAngle: true,
        stops: [
            new(IsHighlight: true, Opacity: 0.34, Offset: 0),
            new(IsHighlight: true, Opacity: 0.06, Offset: 0.5),
            new(IsHighlight: false, Opacity: 0.1, Offset: 1)
        ]);

    /// A vertical emboss lit from the top edge and shaded at the foot.
    public static readonly OhmFinish Embossed = new(kind: Kinds.Embossed, name: "embossed", title: "Embossed",
        drawnSince: OhmVocabulary.Studio,
        stops: [
            new(IsHighlight: true, Opacity: 0.22, Offset: 0),
            new(IsHighlight: true, Opacity: 0, Offset: 0.45),
            new(IsHighlight: false, Opacity: 0.26, Offset: 1)
        ]);

    /// Every finish, in wire tag order.
    public static IReadOnlyList<OhmFinish> All { get; } = [Flat, Sheen, Embossed];

    #endregion

    #region Variables

    /// The member case tag for this finish.
    public Kinds Kind { get; }

    /// The stored and wire name of this finish.
    public string Name { get; }

    /// The term's name in the Studio.
    [Localized]
    public string Title { get; }

    /// The first vocabulary that draws it.
    public OhmVocabulary DrawnSince { get; }

    /// Whether the finish's light falls from a direction, and so reads the ohm's sheen angle.
    public bool HasAngle { get; }

    /// The linear gradient stops laid over the plate, empty for a flat finish.
    public IReadOnlyList<OhmFinishStop> Stops { get; }

    #endregion

    #region Constructors

    private OhmFinish(Kinds kind, string name, string title, OhmVocabulary drawnSince, bool hasAngle = false,
        IReadOnlyList<OhmFinishStop>? stops = null) {
        Kind = kind;
        Name = name;
        Title = title;
        DrawnSince = drawnSince;
        HasAngle = hasAngle;
        Stops = stops ?? [];
    }

    #endregion

    #region Actions - Lookup

    /// The finish with stored name `name`, or null if none matches.
    public static OhmFinish? Named(string? name) => All.FirstOrDefault(finish => finish.Name == name);

    #endregion
}
