namespace OhmKernel.Contracts;

/// Something the operating system offers only from a version of its own, which
/// the platform finds out at run time and names when it asks the core what to
/// offer. A feature travels as its index in `All`, so `All` is append-only.
public sealed class OperatingSystemFeature {
    #region Static Variables

    /// The system translates a page without showing its own interface, so a
    /// page can translate without the person asking: macOS 26, and every
    /// iPhone and iPad release Ohm runs on.
    public static readonly OperatingSystemFeature AutomaticTranslation = new(name: "automaticTranslation");

    /// WebKit exposes the 60 frames a second page-rendering preference on this
    /// operating system, so Feature Flags can offer Allow 120 FPS.
    public static readonly OperatingSystemFeature HighFrameRateFeatureFlag = new(name: "highFrameRateFeatureFlag");

    public static IReadOnlyList<OperatingSystemFeature> All { get; } = [AutomaticTranslation, HighFrameRateFeatureFlag];

    #endregion

    #region Variables

    public string Name { get; }

    #endregion

    #region Constructors

    private OperatingSystemFeature(string name) {
        Name = name;
    }

    #endregion

    #region Actions - Lookup

    public static OperatingSystemFeature? Named(string? name) => All.FirstOrDefault(feature => feature.Name == name);

    #endregion
}
