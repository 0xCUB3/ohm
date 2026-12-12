namespace OhmKernel.Contracts;

/// A color as a person picks it in Ohm, as the Mac's `OhmColorFill`: one color, or a
/// gradient of two or three that runs as <see cref="Kind"/> toward <see cref="Degrees"/>, 0 left to
/// right and 90 top to bottom. It keeps its first <see cref="MaximumColors"/> colors, and a fill made of
/// none is the neutral gray of a folder. It draws as a <see cref="DrawnFill"/>. Equal to another that
/// holds the same colors and runs the same way.
public sealed record ColorFill(IReadOnlyList<BrandColor> Colors, SpaceGradientKind Kind, double Degrees) {
    #region Static Variables

    /// The fewest colors a fill holds.
    public const int MinimumColors = 1;

    /// The most colors a gradient holds.
    public const int MaximumColors = 3;

    /// How many colors an angular fill is drawn with round its middle, one a wedge.
    public const int SweepSamples = 96;

    /// How many OKLab steps fill each span between two blending stops, so a renderer that blends
    /// neighbors in sRGB draws the perceptual gradient.
    private const int DenseSteps = 6;

    /// Where a fill of one color runs, should it become a gradient: top to bottom.
    private const double DownDegrees = 90;

    #endregion

    #region Variables

    /// The fill's colors, from one to <see cref="MaximumColors"/>, including when a copy replaces them.
    public IReadOnlyList<BrandColor> Colors {
        get;
        init => field = Kept(value);
    } = Kept(Colors);

    /// Whether the fill is a gradient rather than one color.
    internal bool IsGradient => Colors.Count > MinimumColors;

    /// The fill a step off itself, each color shaded as the harmony shades it, running the same way.
    internal ColorFill Shaded => this with { Colors = [.. Colors.Select(ColorHarmony.Shade)] };

    /// The fill as a color popover edits it, as the Mac's `OhmColorPopover` opens on it: every gradient runs
    /// straight, so one of another kind takes a line, keeping its colors and direction; one color stays as it is.
    internal ColorFill Straight => IsGradient ? this with { Kind = SpaceGradientKind.Linear } : this;

    /// The gradient this fill's colors after its first make, or the plain gradient for one color, as
    /// the Mac's `SpaceBranding.gradient(after:)`.
    internal BrandGradient GradientAfterFirst => IsGradient ? new(new([.. Colors.Skip(1)]), Kind.Stored, Degrees) : BrandGradient.Plain;

    #endregion

    #region Actions - Making

    /// `color` alone.
    internal static ColorFill Of(BrandColor color) => new([color], SpaceGradientKind.Linear, DownDegrees);

    /// `first` running on into `gradient`'s colors, as the gradient runs, or alone without one, as the
    /// Mac's `SpaceBranding.fill(_:into:)`.
    internal static ColorFill Running(BrandColor first, BrandGradient? gradient) => gradient is null || gradient.IsPlain
        ? Of(first)
        : new([first, .. gradient.Colors.Colors], gradient.Kind ?? SpaceGradientKind.Linear, gradient.Angle);

    /// `colors` as a fill keeps them: the first `MaximumColors`, or the neutral gray for none.
    private static IReadOnlyList<BrandColor> Kept(IReadOnlyList<BrandColor> colors) {
        ArgumentNullException.ThrowIfNull(colors);
        return colors.Count == 0 ? [FolderState.DefaultColor] : [.. colors.Take(MaximumColors)];
    }

    #endregion

    #region Actions - Adding

    /// This fill with a color added where the harmony puts it, running the same way, as the
    /// Mac's `OhmColorStops.add(to:)`: a second beside the first; a third that reruns Ohm's run
    /// from the first, putting the second back where the first now wants it, when
    /// <paramref name="ohmPlacedSecond"/> says Ohm placed the second color and the person has not
    /// moved it since; or else a third that carries on the person's two. A fill that holds
    /// <see cref="MaximumColors"/> stays as it is.
    internal ColorFill Harmonized(bool ohmPlacedSecond) {
        if (Colors.Count >= MaximumColors) return this;
        if (!IsGradient) return this with { Colors = [Colors[0], ColorHarmony.Run(Colors[0])[0]] };
        return ohmPlacedSecond
            ? this with { Colors = [Colors[0], .. ColorHarmony.Run(Colors[0])] }
            : this with { Colors = [.. Colors, ColorHarmony.Third(Colors[0], Colors[1])] };
    }

    #endregion

    #region Actions - Softening

    /// This fill with each of its colors `share` of the way toward `ground`, mixed in OKLab, running
    /// the same way.
    internal ColorFill Softened(BrandColor ground, double share) {
        ArgumentNullException.ThrowIfNull(ground);
        return this with { Colors = [.. Colors.Select(color => PerceptualColor.Mix(color, ground, share))] };
    }

    #endregion

    #region Actions - Drawing

    /// The fill as every platform draws it: its one color, or its kind's gradient.
    internal DrawnFill Drawn() =>
        IsGradient ? Kind.Drawing(this) : new SolidDrawnFill(this, Colors[0], Colors[0].TextTone, FillLabel.Color);

    /// The fill's color `fraction` of the way along it, for a mark that wears one color.
    internal BrandColor ColorAt(double fraction) => IsGradient ? Along(DenseStops(Colors), fraction) : Colors[0];

    /// The stops a renderer that blends neighbors in sRGB draws for this fill.
    internal IReadOnlyList<DrawnStop> DenseStops() => DenseStops(Colors);

    /// The colors an angular fill wears round its middle, one at the middle of each of
    /// `SweepSamples` equal wedges, turning from its first color back to it.
    internal IReadOnlyList<BrandColor> Sweep() {
        var loop = DenseStops([.. Colors, Colors[0]]);
        return [.. Enumerable.Range(0, SweepSamples).Select(wedge => Along(loop, (wedge + 0.5) / SweepSamples))];
    }

    /// The blending stops of `colors`, each span between two filled with `DenseSteps` stops mixed in
    /// OKLab.
    private static List<DrawnStop> DenseStops(IReadOnlyList<BrandColor> colors) {
        var coarse = PerceptualColor.BlendingStops(colors);
        List<DrawnStop> stops = [new(coarse[0].Color, coarse[0].Location)];
        for (int index = 1; index < coarse.Count; index++) {
            var (from, to) = (coarse[index - 1], coarse[index]);
            for (int step = 1; step <= DenseSteps; step++) {
                double amount = (double)step / DenseSteps;
                stops.Add(new(PerceptualColor.Mix(from.Color, to.Color, amount), from.Location + ((to.Location - from.Location) * amount)));
            }
        }
        return stops;
    }

    /// The color at `fraction` along `stops`, mixed in OKLab between the two either side of it, or the
    /// first color before the second stop or past the last.
    private static BrandColor Along(List<DrawnStop> stops, double fraction) {
        int after = stops.FindIndex(stop => stop.Location >= fraction);
        if (after <= 0) return stops[0].Color;
        var (from, to) = (stops[after - 1], stops[after]);
        double span = to.Location - from.Location;
        return PerceptualColor.Mix(from.Color, to.Color, span > 0 ? (fraction - from.Location) / span : 0);
    }

    #endregion

    #region Actions - Equality

    public bool Equals(ColorFill? other) =>
        other is not null && Colors.SequenceEqual(other.Colors) && Kind == other.Kind && Degrees.Equals(other.Degrees);

    public override int GetHashCode() => HashCode.Combine(Colors.Aggregate(Colors.Count, HashCode.Combine), Kind, Degrees);

    #endregion
}
