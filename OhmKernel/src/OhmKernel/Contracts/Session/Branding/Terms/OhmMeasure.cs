namespace OhmKernel.Contracts;

/// A number that sizes, counts or turns part of a ohm: the range the
/// renderer draws it in, the value it takes unless set, and the ohms it
/// shapes at all.
public sealed class OhmMeasure {
    #region Static Variables

    /// The plate's diameter as a fraction of the icon, before the ohm's own plate scale.
    public const double PlateFraction = 0.78;

    /// The inner edge's stroke width as a fraction of the plate side per unit edge width.
    public const double EdgeWidthFraction = 0.06;

    /// The narrowest inner edge stroke, in points.
    public const double MinimumEdgeWidth = 0.75;

    /// The outer outline's stroke width as a fraction of the icon size.
    public const double OutlineWidthFraction = 0.012;

    /// The narrowest outer outline stroke, in points.
    public const double MinimumOutlineWidth = 0.6;

    /// The plate's scale factor relative to its default diameter.
    public static readonly OhmMeasure PlateScale = new(name: "plateScale", minimum: 0.7, maximum: 1.15, defaultValue: 1,
        value: ohm => ohm.PlateScale);

    /// The inner edge's stroke weight.
    public static readonly OhmMeasure EdgeWidth = new(name: "edgeWidth", minimum: 0, maximum: 1, defaultValue: 0,
        value: ohm => ohm.EdgeWidth);

    /// The number of repeated pieces in a counted field division.
    public static readonly OhmMeasure DivisionCount = new(name: "divisionCount", minimum: 2, maximum: 8,
        defaultValue: SpaceOhm.DefaultDivisionCount, value: ohm => ohm.DivisionCount, shapes: ohm => ohm.FieldDivision.IsCounted,
        isCount: true);

    /// The band's width multiplier.
    public static readonly OhmMeasure OrdinaryWidth = new(name: "ordinaryWidth", minimum: 0.5, maximum: 1.6, defaultValue: 1,
        value: ohm => ohm.OrdinaryWidth);

    /// The border's stroke weight multiplier.
    public static readonly OhmMeasure TrimWeight = new(name: "trimWeight", minimum: 0.5, maximum: 2, defaultValue: 1,
        value: ohm => ohm.TrimWeight);

    /// The number of repeated elements in a counted border.
    public static readonly OhmMeasure TrimDetail = new(name: "trimDetail", minimum: 6, maximum: 24,
        defaultValue: SpaceOhm.DefaultTrimDetail, value: ohm => ohm.TrimDetail, shapes: ohm => ohm.Trim.IsCounted, isCount: true);

    /// The figure's size multiplier.
    public static readonly OhmMeasure ChargeScale = new(name: "chargeScale", minimum: 0.6, maximum: 1.5, defaultValue: 1,
        value: ohm => ohm.ChargeScale);

    /// The figure's vertical offset as a fraction of the icon size.
    public static readonly OhmMeasure ChargeOffset = new(name: "chargeOffset", minimum: -0.2, maximum: 0.2, defaultValue: 0,
        value: ohm => ohm.ChargeOffset);

    /// The angle of a sheen finish, in degrees.
    public static readonly OhmMeasure SheenAngle = new(name: "sheenAngle", minimum: 0, maximum: 360, defaultValue: 45,
        value: ohm => ohm.SheenAngle);

    /// The number of scallops around a seal backplate.
    public static readonly OhmMeasure SealTeeth = new(name: "sealTeeth", minimum: 6, maximum: 24, defaultValue: 12,
        value: ohm => ohm.SealTeeth, shapes: ohm => ohm.Backplate.HasTeeth, isCount: true);

    public static IReadOnlyList<OhmMeasure> All { get; } =
        [PlateScale, EdgeWidth, DivisionCount, OrdinaryWidth, TrimWeight, TrimDetail, ChargeScale, ChargeOffset, SheenAngle, SealTeeth];

    #endregion

    #region Variables

    public string Name { get; }
    public double Minimum { get; }
    public double Maximum { get; }

    /// The value a ohm takes unless set, and which the Studio vocabulary is
    /// needed to draw it away from.
    public double Default { get; }

    /// Whether the measure counts whole pieces rather than sizing them.
    public bool IsCount { get; }

    private readonly Func<SpaceOhm, double> value;
    private readonly Func<SpaceOhm, bool> shapes;

    #endregion

    #region Constructors

    private OhmMeasure(string name, double minimum, double maximum, double defaultValue, Func<SpaceOhm, double> value,
        Func<SpaceOhm, bool>? shapes = null, bool isCount = false) {
        Name = name;
        Minimum = minimum;
        Maximum = maximum;
        Default = defaultValue;
        IsCount = isCount;
        this.value = value;
        this.shapes = shapes ?? (_ => true);
    }

    #endregion

    #region Actions - Lookup

    public static OhmMeasure? Named(string? name) => All.FirstOrDefault(measure => measure.Name == name);

    #endregion

    #region Actions - Values

    /// `measure` within the range; one that is not a number takes the default.
    public double Clamped(double measure) => double.IsFinite(measure) ? Math.Clamp(measure, Minimum, Maximum) : Default;

    /// A count within the range.
    public int Clamped(int count) => Math.Clamp(count, (int)Minimum, (int)Maximum);

    /// Whether `ohm` draws this measure away from its default.
    public bool IsMoved(SpaceOhm ohm) {
        ArgumentNullException.ThrowIfNull(ohm);
        return shapes(ohm) && value(ohm) != Default;
    }

    #endregion
}
