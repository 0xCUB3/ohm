namespace OhmKernel.Contracts;

/// Where Ohm puts the colors it adds to a gradient, as the Mac's `OhmColorHarmony`, worked
/// in OKLCH so a hue turn keeps the lightness the eye sees. Each added color turns 45° on from the last,
/// whichever way keeps its colors vivid and clear of mud; it steps lighter from a dark or middling color
/// and darker from a near-white one, leaning toward where its hue is most vivid, never so far that the
/// text over the gradient reads under 4.5:1; and it is vivid enough to show within what sRGB holds, a
/// muted color keeping muted partners and a gray keeping gray ones.
internal sealed class ColorHarmony {
    #region Types

    /// A color the harmony placed, as the Mac's `OhmColorHarmony.Placed`: its lightness and
    /// chroma as settled, before a color holds them within range, its hue in degrees, and the way its
    /// lightness went, 1 lighter or −1 darker.
    private readonly record struct HarmonyPlacement(double Lightness, double Chroma, double Degrees, double Direction) {
        /// The placed color as the eye measures it.
        internal PerceptualColor Perceived => new(Lightness, Chroma, Degrees / 360);
    }

    #endregion

    #region Static Variables

    /// How far a shade steps from the color it stands off.
    private const double ShadeStep = 0.10;

    /// Below this chroma a color has no hue to speak of, and below `TintedChroma` it is a tinted neutral.
    private const double AchromaticChroma = 0.012;
    private const double TintedChroma = 0.04;

    /// How far each added color turns from the last, in degrees.
    private const double HueStep = 45;

    /// The lightness step to the second color, and on to the third.
    private const double SecondStep = 0.12;
    private const double ThirdStep = 0.08;

    /// The least lightness a second color must move to keep its way.
    private const double LeastStep = 0.06;

    /// How far a placed color may fall short of <see cref="LeastStep"/> and still keep its way.
    /// A clamped pull lands the step on exactly 0.06, so without it the last bit of `cbrt` and `pow`
    /// decides which way a vivid blue's run turns.
    private const double StepTolerance = 1e-9;

    /// The most an added color's lightness strays from the color it follows.
    private const double FarthestStep = 0.18;

    /// The share of the way to its hue's vivid lightness an added color leans.
    private const double CuspPull = 0.25;

    /// The share of what sRGB holds that an added color's chroma may use.
    private const double GamutShare = 0.90;

    /// A color this light or lighter takes darker partners.
    private const double NearWhite = 0.86;

    /// The lightest a hued and a gray added color may be, and the darkest.
    private const double LightestColor = 0.92;
    private const double LightestGray = 0.95;
    private const double DarkestGray = 0.18;

    /// How far below its vivid lightness a warm color on a light gradient may sit before it is lifted.
    private const double MudLift = 0.15;

    /// The contrast the text keeps over every added color, how far each nudge for it moves, and how many.
    private const double TextContrast = 4.5;
    private const double TextNudge = 0.005;
    private const int TextSteps = 80;

    /// The chroma floors on a dark gradient, a light one, and a pastel one, from `Pastel` lightness.
    private const double DarkLeast = 0.07;
    private const double LightLeast = 0.09;
    private const double PastelLeast = 0.05;
    private const double Pastel = 0.85;

    /// How far past the colors it follows an added color's chroma may go, and a muted family's range.
    private const double MostAbove = 0.10;
    private const double TintedLeast = 0.03;
    private const double TintedMost = 0.06;

    /// Scores this close are a tie, which turns the hue upward.
    private const double Tie = 0.05;

    /// Two placed colors farther apart than this contrast, and the third turns only `NarrowTurn`.
    private const double ContrastingTurn = 120;
    private const double NarrowTurn = 30;

    /// Two grays this close in lightness have no trend to carry on.
    private const double FlatStep = 0.02;

    /// The lightness step a third color takes after two placed ones, from half their step.
    private const double LeastThirdStep = 0.04;
    private const double MostThirdStep = 0.10;

    #endregion

    #region Variables

    /// Whether the colors have no hue to speak of.
    private readonly bool isAchromatic;

    /// Whether the colors are a muted family, a tinted neutral such as cream or slate.
    private readonly bool isTinted;

    /// Whether white text reads better than black over the colors, which the added ones keep.
    private readonly bool isDark;

    /// The contrast every added color keeps with the text: 4.5:1, or the color it follows's own when lower.
    private readonly double textFloor;

    #endregion

    #region Constructors

    private ColorHarmony(PerceptualColor reading, bool isAchromatic, bool isTinted) {
        this.isAchromatic = isAchromatic;
        this.isTinted = isTinted;
        double luminance = reading.Color.WcagLuminance;
        double onWhite = BrandColor.Contrast(1, luminance);
        double onBlack = BrandColor.Contrast(0, luminance);
        isDark = onWhite >= onBlack;
        textFloor = Math.Min(TextContrast, isDark ? onWhite : onBlack);
    }

    #endregion

    #region Actions - Adding

    /// The second and third colors Ohm adds beside `first`, in order: the second is the one a person
    /// gets first, and the third follows it when they add another without moving the second.
    internal static IReadOnlyList<BrandColor> Run(BrandColor first) {
        ArgumentNullException.ThrowIfNull(first);
        var color = first.Perceived;
        bool isAchromatic = color.Chroma < AchromaticChroma;
        ColorHarmony harmony = new(color, isAchromatic, !isAchromatic && color.Chroma < TintedChroma);
        double direction = harmony.isDark || color.Lightness < NearWhite ? 1 : -1;
        if (isAchromatic) return harmony.GrayRun(color, direction);
        var rising = harmony.Candidate(color, direction, turn: 1);
        var falling = harmony.Candidate(color, direction, turn: -1);
        bool tied = Math.Abs(rising.Score - falling.Score) < Tie;
        return tied || rising.Score >= falling.Score ? rising.Colors : falling.Colors;
    }

    /// The color Ohm adds after a person placed `first` and `second`: their turn of the wheel carried
    /// on, a little less far when their colors contrast, and their step of lightness carried on too.
    internal static BrandColor Third(BrandColor first, BrandColor second) {
        ArgumentNullException.ThrowIfNull(first);
        ArgumentNullException.ThrowIfNull(second);
        var a = first.Perceived;
        var b = second.Perceived;
        bool firstIsGray = a.Chroma < AchromaticChroma;
        bool secondIsGray = b.Chroma < AchromaticChroma;
        if (firstIsGray && secondIsGray) return GrayThird(a, b);
        if (secondIsGray) return Run(first)[0];
        ColorHarmony harmony = new(b, isAchromatic: false, isTinted: b.Chroma < TintedChroma);
        double turn = firstIsGray ? HueStep : PerceptualColor.ShorterTurn(a.Degrees, b.Degrees);
        double sign = turn >= 0 ? 1 : -1;
        double width = Math.Abs(turn) <= ContrastingTurn ? Math.Min(Math.Max(Math.Abs(turn), NarrowTurn), HueStep) : NarrowTurn;
        double step = Math.Min(Math.Max(Math.Abs(b.Lightness - a.Lightness) / 2, LeastThirdStep), MostThirdStep);
        HarmonyPlacement? earliest = null;
        foreach (double way in (ReadOnlySpan<double>)[sign, -sign]) {
            var placed = harmony.Place(b.Lightness, (a.Chroma + b.Chroma) / 2, b.Degrees + way * width,
                b.Lightness >= a.Lightness ? 1 : -1, step, mayFlip: false);
            if (!placed.Perceived.IsMuddy) return placed.Perceived.Color;
            earliest ??= placed;
        }
        return earliest is { } fallback ? fallback.Perceived.Color : second;
    }

    /// The shade of `color` that stands just off it: its hue and chroma a step lighter, or a step darker
    /// from a near-white color. A Space's Pattern takes it from the Background, so a ohm's field reads
    /// against the sidebar it sits on.
    internal static BrandColor Shade(BrandColor color) {
        ArgumentNullException.ThrowIfNull(color);
        var shaded = color.Perceived;
        double step = shaded.Lightness < NearWhite ? ShadeStep : -ShadeStep;
        return new PerceptualColor(shaded.Lightness + step, shaded.Chroma, shaded.Hue).Color;
    }

    #endregion

    #region Actions - Placing

    /// The two grays Ohm adds beside a gray.
    private IReadOnlyList<BrandColor> GrayRun(PerceptualColor color, double direction) {
        var second = Place(color.Lightness, 0, color.Degrees, direction, SecondStep, mayFlip: true);
        var third = Place(second.Lightness, 0, color.Degrees, second.Direction, ThirdStep, mayFlip: false);
        return [second.Perceived.Color, third.Perceived.Color];
    }

    /// The run turning `turn` (1 up, −1 down) round the wheel, and how well it suits.
    private (double Score, IReadOnlyList<BrandColor> Colors) Candidate(PerceptualColor color, double direction, double turn) {
        var second = Place(color.Lightness, color.Chroma, color.Degrees + turn * HueStep, direction, SecondStep, mayFlip: true);
        double reference = isTinted ? color.Chroma : Math.Max(color.Chroma, second.Chroma);
        var third = Place(second.Lightness, reference, color.Degrees + 2 * turn * HueStep, second.Direction, ThirdStep, mayFlip: false);
        double score = second.Chroma / WantedChroma(second.Lightness, color.Chroma)
            + 0.5 * third.Chroma / WantedChroma(third.Lightness, reference) - MudPenalty(second) - MudPenalty(third);
        return (score, [second.Perceived.Color, third.Perceived.Color]);
    }

    /// The gray Ohm adds after two placed grays: their trend carried on, or a step from the last.
    private static BrandColor GrayThird(PerceptualColor a, PerceptualColor b) {
        double step = b.Lightness - a.Lightness;
        bool isDark = new ColorHarmony(b, isAchromatic: true, isTinted: false).isDark;
        double lightness = Math.Abs(step) > FlatStep ? b.Lightness + step / 2 : b.Lightness + (isDark ? 1 : -1) * ThirdStep;
        return new PerceptualColor(Math.Min(Math.Max(lightness, DarkestGray), LightestGray), 0, b.Hue).Color;
    }

    /// The color at `degrees` a `step` of lightness on from `lightness` in `direction`, leaning toward
    /// where its hue is most vivid. One that can barely move that way, as a middling color at the edge
    /// of white text cannot grow lighter, goes the other way when `mayFlip`.
    private HarmonyPlacement Place(double lightness, double reference, double degrees, double direction, double step,
        bool mayFlip) {
        double target = lightness + direction * step;
        double pull = isAchromatic ? 0 : CuspPull * (PerceptualColor.CuspLightness(degrees) - target) * (isTinted ? 0.5 : 1);
        if (pull * direction < 0) pull = direction * Math.Max(pull * direction, -step / 2);
        var (settled, chroma) = Settle(target + pull, lightness, reference, degrees);
        bool barelyMoves = (settled - lightness) * direction < LeastStep - StepTolerance;
        if (!mayFlip || !barelyMoves) return new(settled, chroma, degrees, direction);
        var (flipped, flippedChroma) = Settle(lightness - direction * step, lightness, reference, degrees);
        return new(flipped, flippedChroma, degrees, -direction);
    }

    /// `target` held near `lightness`, lifted clear of mud on a light gradient, and moved until the
    /// text reads over it, with the chroma that suits it there.
    private (double Lightness, double Chroma) Settle(double target, double lightness, double reference, double degrees) {
        double lightest = isAchromatic ? LightestGray : LightestColor;
        double settled = Math.Min(Math.Max(target, Math.Max(DarkestGray, lightness - FarthestStep)),
            Math.Min(lightest, lightness + FarthestStep));
        double turned = (degrees % 360 + 360) % 360;
        if (!isDark && !isAchromatic && PerceptualColor.IsWarm(turned))
            settled = Math.Max(settled, PerceptualColor.CuspLightness(degrees) - MudLift);
        double chroma = ChromaAt(settled, degrees, reference);
        for (int nudge = 0; nudge < TextSteps && !ReadsText(settled, chroma, degrees); nudge++) {
            settled += isDark ? -TextNudge : TextNudge;
            chroma = ChromaAt(settled, degrees, reference);
        }
        return (settled, chroma);
    }

    #endregion

    #region Actions - Measuring

    /// The chroma an added color wants beside colors of `reference` chroma.
    private double WantedChroma(double lightness, double reference) {
        if (isTinted) return Math.Min(Math.Max(reference * 2, TintedLeast), TintedMost);
        double least = isDark ? DarkLeast : LightGradientLeast(lightness);
        return Math.Min(Math.Max(reference * 1.1, least), reference + MostAbove);
    }

    /// The chroma floor on a light gradient: a pastel one's from `Pastel` lightness.
    private static double LightGradientLeast(double lightness) => lightness >= Pastel ? PastelLeast : LightLeast;

    /// The chroma an added color takes: what it wants, within what sRGB holds there, with room to spare.
    private double ChromaAt(double lightness, double degrees, double reference) => isAchromatic ? 0
        : Math.Min(WantedChroma(lightness, reference), GamutShare * PerceptualColor.MaximumChroma(lightness, degrees / 360));

    /// Whether the text reads over the color well enough.
    private bool ReadsText(double lightness, double chroma, double degrees) =>
        BrandColor.Contrast(isDark ? 1 : 0, new PerceptualColor(lightness, chroma, degrees / 360).Color.WcagLuminance) >= textFloor;

    /// What mud costs a candidate run: one for each muddy color.
    private static double MudPenalty(HarmonyPlacement placed) => placed.Perceived.IsMuddy ? 1 : 0;

    #endregion
}
