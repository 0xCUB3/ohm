using System.Globalization;
using System.Text;

namespace OhmKernel.Contracts;

/// The shape a ohm is drawn on. Fixed shapes carry their outline in the unit box (0 to 1 on both axes);
/// a seal depends on its scallop count and is computed by each platform through the generated visitor.
[HasVisitor]
public sealed class OhmBackplate {
    #region Types

    /// Each platform draws each shape's outline, so its renderer switches over the kind.
    public enum Kinds {
        None, Circle, Shield, FrenchShield, Diamond, Seal, Hexagon, Octagon, RoundedSquare, Oval, Banner, Badge, SoftShield,
        SoftHexagon, Ribbon
    }

    #endregion

    #region Static Variables

    /// The inner valley radius of a scalloped seal as a fraction of its outer radius.
    public const double ScallopInnerRatio = 0.9;

    /// The quadratic curve control radius of a scalloped seal as a fraction of its outer radius.
    public const double ScallopControlRatio = 1.08;

    /// The fewest scallops a seal draws.
    public const int MinimumScallops = 6;

    /// No plate behind the figure.
    public static readonly OhmBackplate None = new(kind: Kinds.None, name: "none", title: "None",
        drawnSince: OhmVocabulary.Baseline, hasPlate: false);

    /// A circular plate filling the unit box.
    public static readonly OhmBackplate Circle = new(kind: Kinds.Circle, name: "circle", title: "Round",
        drawnSince: OhmVocabulary.Baseline, unitPath: "M0 0.5A0.5 0.5 0 1 0 1 0.5A0.5 0.5 0 1 0 0 0.5Z");

    /// A classic pointed heraldic shield.
    public static readonly OhmBackplate Shield = new(kind: Kinds.Shield, name: "shield", title: "Shield",
        drawnSince: OhmVocabulary.Baseline,
        unitPath: "M0.06 0.08L0.94 0.08L0.94 0.46Q0.94 0.86 0.5 0.98Q0.06 0.86 0.06 0.46Z");

    /// A taller, fuller French shield with rounded lower corners.
    public static readonly OhmBackplate FrenchShield = new(kind: Kinds.FrenchShield, name: "frenchShield", title: "French Shield",
        drawnSince: OhmVocabulary.Studio,
        unitPath: "M0.08 0.04L0.92 0.04L0.92 0.7Q0.92 0.97 0.5 0.97Q0.08 0.97 0.08 0.7Z");

    /// A lozenge standing on its bottom point.
    public static readonly OhmBackplate Diamond = new(kind: Kinds.Diamond, name: "diamond", title: "Lozenge",
        drawnSince: OhmVocabulary.Baseline, unitPath: "M0.5 0.02L0.96 0.5L0.5 0.98L0.04 0.5Z");

    /// A scalloped wax seal whose outline depends on the ohm's scallop count.
    public static readonly OhmBackplate Seal = new(kind: Kinds.Seal, name: "seal", title: "Seal",
        drawnSince: OhmVocabulary.Baseline, hasTeeth: true);

    /// A regular hexagon standing on a point.
    public static readonly OhmBackplate Hexagon = new(kind: Kinds.Hexagon, name: "hexagon", title: "Hexagon",
        drawnSince: OhmVocabulary.Baseline, unitPath: UnitPolygonPath(sides: 6, rotation: -Math.PI / 2));

    /// A regular octagon with flat top and bottom edges.
    public static readonly OhmBackplate Octagon = new(kind: Kinds.Octagon, name: "octagon", title: "Octagon",
        drawnSince: OhmVocabulary.Customization, unitPath: UnitPolygonPath(sides: 8, rotation: Math.PI / 8));

    /// A square inset from the edges with rounded corners.
    public static readonly OhmBackplate RoundedSquare = new(kind: Kinds.RoundedSquare, name: "roundedSquare", title: "Rounded Square",
        drawnSince: OhmVocabulary.Customization,
        unitPath: "M0.27 0.05H0.73A0.22 0.22 0 0 1 0.95 0.27V0.73A0.22 0.22 0 0 1 0.73 0.95H0.27A0.22 0.22 0 0 1 0.05 0.73V0.27A0.22 0.22 0 0 1 0.27 0.05Z");

    /// A vertical oval inset from the left and right edges.
    public static readonly OhmBackplate Oval = new(kind: Kinds.Oval, name: "oval", title: "Oval",
        drawnSince: OhmVocabulary.Studio, unitPath: "M0.11 0.5A0.39 0.5 0 1 0 0.89 0.5A0.39 0.5 0 1 0 0.11 0.5Z");

    /// A hanging banner tapering to a point at its foot.
    public static readonly OhmBackplate Banner = new(kind: Kinds.Banner, name: "banner", title: "Banner",
        drawnSince: OhmVocabulary.Studio, unitPath: "M0.12 0.04L0.88 0.04L0.88 0.76L0.5 0.97L0.12 0.76Z");

    /// A badge domed across the top and pointed at its foot.
    public static readonly OhmBackplate Badge = new(kind: Kinds.Badge, name: "badge", title: "Badge",
        drawnSince: OhmVocabulary.Studio, unitPath: UnitBadgePath());

    /// A shield with rounded shoulders and a full curve down to its point.
    public static readonly OhmBackplate SoftShield = new(kind: Kinds.SoftShield, name: "softShield", title: "Soft Shield",
        drawnSince: OhmVocabulary.Simple,
        unitPath: "M0.18 0.1H0.82Q0.9 0.1 0.9 0.18V0.48C0.9 0.74 0.72 0.88 0.5 0.96C0.28 0.88 0.1 0.74 0.1 0.48V0.18Q0.1 0.1 0.18 0.1Z");

    /// A hexagon standing on a point, its corners rounded.
    public static readonly OhmBackplate SoftHexagon = new(kind: Kinds.SoftHexagon, name: "softHexagon", title: "Soft Hexagon",
        drawnSince: OhmVocabulary.Simple,
        unitPath: "M0.4134 0.0898Q0.5 0.04 0.5866 0.0898L0.8134 0.2202Q0.9 0.27 0.9 0.37L0.9 0.63Q0.9 0.73 0.8134 0.7798L0.5866 0.9102Q0.5 0.96 0.4134 0.9102L0.1866 0.7798Q0.1 0.73 0.1 0.63L0.1 0.37Q0.1 0.27 0.1866 0.2202Z");

    /// A ribbon hanging from rounded shoulders, notched at its foot.
    public static readonly OhmBackplate Ribbon = new(kind: Kinds.Ribbon, name: "ribbon", title: "Ribbon",
        drawnSince: OhmVocabulary.Simple,
        unitPath: "M0.14 0.16Q0.14 0.06 0.24 0.06L0.76 0.06Q0.86 0.06 0.86 0.16L0.86 0.84Q0.86 0.94 0.7726 0.8914L0.5874 0.7886Q0.5 0.74 0.4126 0.7886L0.2274 0.8914Q0.14 0.94 0.14 0.84Z");

    /// Every backplate shape, in wire tag order.
    public static IReadOnlyList<OhmBackplate> All { get; } =
        [None, Circle, Shield, FrenchShield, Diamond, Seal, Hexagon, Octagon, RoundedSquare, Oval, Banner, Badge, SoftShield, SoftHexagon,
            Ribbon];

    /// The shapes More Customization offers, in the order its gallery shows them, as the Mac's `OhmBackplate.offered`.
    internal static IReadOnlyList<OhmBackplate> Offered { get; } = [Shield, FrenchShield, Circle, Seal, Hexagon, Octagon, Diamond, Banner];

    #endregion

    #region Variables

    /// The member case tag for this backplate.
    public Kinds Kind { get; }

    /// The stored and wire name of this backplate.
    public string Name { get; }

    /// The shape's name in the gallery.
    [Localized]
    public string Title { get; }

    /// The first vocabulary that draws the shape.
    public OhmVocabulary DrawnSince { get; }

    /// Whether the shape draws a plate at all.
    public bool HasPlate { get; }

    /// Whether the shape's edge is scalloped, and so reads the ohm's seal teeth.
    public bool HasTeeth { get; }

    /// The plate's outline in the unit box (0 to 1 on both axes) as SVG path commands, or null for none or a computed seal.
    public string? UnitPath { get; }

    #endregion

    #region Constructors

    private OhmBackplate(Kinds kind, string name, string title, OhmVocabulary drawnSince, bool hasPlate = true,
        bool hasTeeth = false, string? unitPath = null) {
        Kind = kind;
        Name = name;
        Title = title;
        DrawnSince = drawnSince;
        HasPlate = hasPlate;
        HasTeeth = hasTeeth;
        UnitPath = unitPath;
    }

    #endregion

    #region Actions - Lookup

    /// The backplate with stored name `name`, or null if none matches.
    public static OhmBackplate? Named(string? name) => All.FirstOrDefault(backplate => backplate.Name == name);

    #endregion

    #region Actions - Unit Paths

    /// A regular polygon inscribed in the unit box, rotated by `rotation` radians.
    private static string UnitPolygonPath(int sides, double rotation) {
        var path = new StringBuilder();
        for (int index = 0; index < sides; index++) {
            double angle = rotation + (double)index / sides * 2 * Math.PI;
            double x = 0.5 + Math.Cos(angle) * 0.5;
            double y = 0.5 + Math.Sin(angle) * 0.5;
            path.Append(index == 0 ? 'M' : 'L');
            path.Append(x.ToString("G17", CultureInfo.InvariantCulture));
            path.Append(' ');
            path.Append(y.ToString("G17", CultureInfo.InvariantCulture));
        }
        path.Append('Z');
        return path.ToString();
    }

    /// The badge outline in the unit box: an arc from 160 to 20 degrees around (0.5, 0.44) of radius 0.44, down to (0.5, 0.98).
    private static string UnitBadgePath() {
        const double centerX = 0.5;
        const double centerY = 0.44;
        const double radius = 0.44;
        static string Point(double degrees) {
            double radians = degrees * Math.PI / 180;
            double x = centerX + Math.Cos(radians) * radius;
            double y = centerY + Math.Sin(radians) * radius;
            return $"{x.ToString("G17", CultureInfo.InvariantCulture)} {y.ToString("G17", CultureInfo.InvariantCulture)}";
        }
        return $"M{Point(160)}A0.44 0.44 0 1 1 {Point(20)}L0.5 0.98Z";
    }

    #endregion
}
