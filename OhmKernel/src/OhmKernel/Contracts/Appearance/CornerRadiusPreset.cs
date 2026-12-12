namespace OhmKernel.Contracts;

/// A named corner radius for tabs, pins and the other sidebar rows, as the
/// Mac's corner radius presets. The device keeps the radius itself, so a
/// radius between presets, which earlier releases could store, stays as it
/// is and reads as no preset. A preset travels as its index in `All`, so
/// `All` is append-only.
public sealed class CornerRadiusPreset {
    #region Static Variables

    /// How far a radius may lie from a preset's and still read as it.
    public const double Tolerance = 0.5;

    public static readonly CornerRadiusPreset Square = new(name: "square", title: "Square", radius: 0);
    public static readonly CornerRadiusPreset Soft = new(name: "soft", title: "Soft", radius: 6);
    public static readonly CornerRadiusPreset Round = new(name: "round", title: "Round", radius: AppearanceNumber.CornerRadius.Standard);
    public static readonly CornerRadiusPreset Capsule = new(name: "capsule", title: "Capsule", radius: 40);

    public static IReadOnlyList<CornerRadiusPreset> All { get; } = [Square, Soft, Round, Capsule];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the preset.
    [Localized]
    public string Title { get; }

    /// The radius the preset gives, in points.
    public double Radius { get; }

    #endregion

    #region Constructors

    private CornerRadiusPreset(string name, string title, double radius) {
        Name = name;
        Title = title;
        Radius = radius;
    }

    #endregion

    #region Actions - Lookup

    public static CornerRadiusPreset? Named(string? name) => All.FirstOrDefault(preset => preset.Name == name);

    /// The preset `radius` reads as, within `Tolerance`, or null for one
    /// between presets.
    public static CornerRadiusPreset? Matching(double radius) =>
        double.IsFinite(radius) ? All.FirstOrDefault(preset => Math.Abs(preset.Radius - radius) <= Tolerance) : null;

    #endregion
}
