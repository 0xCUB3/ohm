namespace OhmKernel.Contracts;

/// How a Space's gradient runs: along a line at its angle, out from the
/// middle, or around the middle starting at its angle. A build that can't
/// name a kind draws the gradient along a line.
public sealed class SpaceGradientKind {
    #region Types

    /// Each kind is drawn with a different gradient, so the code that draws a
    /// sidebar switches over the kind.
    public enum Kinds { Linear, Radial, Angular }

    #endregion

    #region Static Variables

    /// Where along a gradient the one color a small mark wears is taken: halfway.
    private const double Middle = 0.5;

    /// The colors run from one edge to the other, toward the fill's direction. A branding keeps it as
    /// no kind, as every build before kinds draws it.
    public static readonly SpaceGradientKind Linear = new(Kinds.Linear, "linear", "Linear", takesDirection: true, storesAsNone: true,
        drawing: fill => new LinearDrawnFill(fill, fill.ColorAt(Middle), fill.Colors[0].TextTone, FillLabel.Gradient, fill.DenseStops(),
            fill.Degrees));

    /// The first color sits in the middle, and the others ring out from it.
    public static readonly SpaceGradientKind Radial = new(Kinds.Radial, "radial", "Radial", takesDirection: false, storesAsNone: false,
        drawing: fill => new RadialDrawnFill(fill, fill.ColorAt(Middle), fill.Colors[0].TextTone, FillLabel.Gradient, fill.DenseStops()));

    /// The colors turn round the middle, starting toward the fill's direction, and come back to the first.
    public static readonly SpaceGradientKind Angular = new(Kinds.Angular, "angular", "Angular", takesDirection: true, storesAsNone: false,
        drawing: fill => new AngularDrawnFill(fill, fill.ColorAt(Middle), fill.Colors[0].TextTone, FillLabel.Gradient, fill.Sweep(),
            fill.Degrees));

    public static IReadOnlyList<SpaceGradientKind> All { get; } = [Linear, Radial, Angular];

    #endregion

    #region Variables

    public Kinds Kind { get; }
    public string Name { get; }

    /// The kind's name where a person picks it.
    [Localized]
    public string Title { get; }

    /// Whether the kind runs in a direction the person can turn, as the Mac's
    /// `OhmGradientKind.takesDirection`.
    public bool TakesDirection { get; }

    /// The kind as a branding keeps it: a linear gradient as no kind.
    internal SpaceGradientKind? Stored => storesAsNone ? null : this;

    private readonly bool storesAsNone;
    private readonly Func<ColorFill, DrawnFill> drawing;

    #endregion

    #region Constructors

    private SpaceGradientKind(Kinds kind, string name, string title, bool takesDirection, bool storesAsNone,
        Func<ColorFill, DrawnFill> drawing) {
        Kind = kind;
        Name = name;
        Title = title;
        TakesDirection = takesDirection;
        this.storesAsNone = storesAsNone;
        this.drawing = drawing;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceGradientKind? Named(string? name) => All.FirstOrDefault(kind => kind.Name == name);

    #endregion

    #region Actions - Drawing

    /// `fill`, a gradient of this kind, as every platform draws it.
    internal DrawnFill Drawing(ColorFill fill) {
        ArgumentNullException.ThrowIfNull(fill);
        return drawing(fill);
    }

    #endregion
}
