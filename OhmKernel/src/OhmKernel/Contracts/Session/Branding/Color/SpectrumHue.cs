namespace OhmKernel.Contracts;

/// A hue of the color popover's spectrum, as the Mac's `OhmColorPopover.spectrum`: hues
/// evenly round the color wheel as the eye sees them, from a red, each at the same soft chroma, a UI
/// color rather than a vivid one, and at a lightness leaning toward where its hue is most vivid, so
/// the yellows stay clear of mustard and the blues aren't washed out. Choosing one sets the chosen
/// handle to its <see cref="Color"/>.
public sealed class SpectrumHue {
    #region Static Variables

    /// The first hue, in degrees, and how far each next one turns.
    private const double FirstDegrees = 25;
    private const double StepDegrees = 30;

    /// The OKLCH lightness and chroma every hue shares, and how far each hue's lightness leans toward
    /// the lightness where it is most vivid.
    private const double Lightness = 0.70;
    private const double Chroma = 0.12;
    private const double CuspPull = 0.4;

    public static readonly SpectrumHue Red = new(step: 0, name: "red", title: "Red");
    public static readonly SpectrumHue Orange = new(step: 1, name: "orange", title: "Orange");
    public static readonly SpectrumHue Yellow = new(step: 2, name: "yellow", title: "Yellow");
    public static readonly SpectrumHue Lime = new(step: 3, name: "lime", title: "Lime");
    public static readonly SpectrumHue Green = new(step: 4, name: "green", title: "Green");
    public static readonly SpectrumHue Mint = new(step: 5, name: "mint", title: "Mint");
    public static readonly SpectrumHue Teal = new(step: 6, name: "teal", title: "Teal");
    public static readonly SpectrumHue Sky = new(step: 7, name: "sky", title: "Sky");
    public static readonly SpectrumHue Blue = new(step: 8, name: "blue", title: "Blue");
    public static readonly SpectrumHue Violet = new(step: 9, name: "violet", title: "Violet");
    public static readonly SpectrumHue Purple = new(step: 10, name: "purple", title: "Purple");
    public static readonly SpectrumHue Pink = new(step: 11, name: "pink", title: "Pink");

    /// Every hue, round the wheel from the red.
    public static IReadOnlyList<SpectrumHue> All { get; } = [Red, Orange, Yellow, Lime, Green, Mint, Teal, Sky, Blue, Violet, Purple, Pink];

    #endregion

    #region Variables

    public string Name { get; }

    /// The hue's name where a person picks it.
    [Localized]
    public string Title { get; }

    /// The color the hue sets.
    public BrandColor Color { get; }

    #endregion

    #region Constructors

    /// The hue `step` turns round the wheel from the first, its color worked out in OKLCH.
    private SpectrumHue(int step, string name, string title) {
        Name = name;
        Title = title;
        double degrees = FirstDegrees + (step * StepDegrees);
        double lightness = Lightness + (CuspPull * (PerceptualColor.CuspLightness(degrees) - Lightness));
        Color = new PerceptualColor(lightness, Chroma, degrees / 360).Color;
    }

    #endregion

    #region Actions - Lookup

    public static SpectrumHue? Named(string? name) => All.FirstOrDefault(hue => hue.Name == name);

    #endregion
}
