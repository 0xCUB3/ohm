namespace OhmKernel.Contracts;

/// A version of the ohm and banner vocabulary every build that draws it
/// draws alike. A look announces the newest vocabulary any of its terms
/// needs, so an older reader of a synced look knows what it cannot draw.
public sealed class OhmVocabulary {
    #region Static Variables

    /// The vocabulary every shipped build draws.
    public static readonly OhmVocabulary Baseline = new(name: "baseline", version: SpaceBranding.BaselineRenderingVersion);
    /// The vocabulary that added the expanded heraldic charges.
    public static readonly OhmVocabulary ExpandedCharges = new(name: "expandedCharges", version: 3);
    /// The vocabulary that added the customization surfaces and backplates.
    public static readonly OhmVocabulary Customization = new(name: "customization", version: 4);
    /// The Ohm Studio vocabulary: parametric shapes, own tinctures, custom
    /// charges, finishes and depth.
    public static readonly OhmVocabulary Studio = new(name: "studio", version: 5);
    /// The simple vocabulary: soft shapes, rounded figures and a figure
    /// raised off its field.
    public static readonly OhmVocabulary Simple = new(name: "simple", version: 6);

    public static IReadOnlyList<OhmVocabulary> All { get; } = [Baseline, ExpandedCharges, Customization, Studio, Simple];

    #endregion

    #region Variables

    public string Name { get; }

    /// The rendering version a look announces when this is the newest
    /// vocabulary it needs.
    public int Version { get; }

    #endregion

    #region Constructors

    private OhmVocabulary(string name, int version) {
        Name = name;
        Version = version;
    }

    #endregion

    #region Actions - Lookup

    public static OhmVocabulary? Named(string? name) => All.FirstOrDefault(vocabulary => vocabulary.Name == name);

    #endregion
}
