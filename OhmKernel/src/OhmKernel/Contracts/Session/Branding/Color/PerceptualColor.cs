namespace OhmKernel.Contracts;

/// A color as the eye measures it, in OKLCH, as the Mac's `OhmPerceptualColor`: its
/// lightness from 0 for black to 1 for white, its chroma, how far it stands from gray, and its hue
/// as a turn of the wheel from 0 up to 1. Turning the hue keeps the lightness the eye sees, which
/// turning an HSL hue does not. Converting back keeps the lightness and hue and gives up chroma
/// until sRGB holds the color. The conversions are Björn Ottosson's,
/// https://bottosson.github.io/posts/oklab/.
internal readonly record struct PerceptualColor {
    #region Static Variables

    /// How many halvings find the most chroma sRGB holds at a lightness and hue, which settles it
    /// to well under a thousandth.
    private const int GamutSteps = 18;

    /// More chroma than any sRGB color has.
    private const double ChromaCeiling = 0.4;

    /// How far past 0 or 1 a linear channel may stray and still count as in sRGB, for rounding.
    private const double GamutTolerance = 0.0001;

    /// The hues that turn to mud when dark, orange through olive, in degrees.
    private const double FirstWarmDegree = 50;
    private const double LastWarmDegree = 125;

    /// How far below its hue's vivid lightness a warm color turns to mud.
    private const double MudDepth = 0.20;

    /// The least chroma a color needs to read as mud rather than gray.
    private const double MudChroma = 0.03;

    /// Neighbors this vivid or more, and more than `BlendTurn` degrees apart, blend round the wheel
    /// in steps of at most `BlendStep` degrees.
    private const double BlendChroma = 0.04;
    private const double BlendTurn = 60;
    private const double BlendStep = 30;

    /// How many points along a turn are checked for mud.
    private const int MudSamples = 12;

    /// Ottosson's sRGB cusp: the lightness at which each 10° of hue from 0 holds the most chroma,
    /// light for yellow and dark for blue-violet.
    private static readonly double[] CuspLightnesses = [
        0.647, 0.639, 0.632, 0.632, 0.681, 0.721, 0.756, 0.790, 0.825, 0.863, 0.909, 0.967,
        0.939, 0.910, 0.876, 0.874, 0.882, 0.889, 0.896, 0.902, 0.882, 0.841, 0.802, 0.762,
        0.717, 0.661, 0.574, 0.465, 0.489, 0.518, 0.552, 0.595, 0.648, 0.697, 0.675, 0.659
    ];

    #endregion

    #region Variables

    internal double Lightness { get; }
    internal double Chroma { get; }

    /// The hue, from 0 up to 1.
    internal double Hue { get; }

    /// The hue in degrees, from 0 up to 360.
    internal double Degrees => Hue * 360;

    /// The color in sRGB: this lightness and hue at the most chroma, up to its own, that sRGB holds.
    internal BrandColor Color {
        get {
            if (Fitting(Lightness, Chroma, Hue) is { } fitting) return fitting;
            double held = HeldChroma(Lightness, Chroma, Hue);
            return Fitting(Lightness, held, Hue) ?? Clamped(Lightness, held, Hue);
        }
    }

    /// Whether the color reads as mud: an orange, yellow or olive well darker than the lightness
    /// where its hue is vivid. Dark yellows and oranges, olive and brown, are the colors people like
    /// least.
    internal bool IsMuddy => Chroma >= MudChroma && IsWarm(Degrees) && Lightness < CuspLightness(Degrees) - MudDepth;

    #endregion

    #region Constructors

    /// A color of `lightness`, held within 0 through 1, `chroma`, never below 0, and `hue`, turned
    /// into 0 up to 1.
    internal PerceptualColor(double lightness, double chroma, double hue) {
        Lightness = Math.Min(Math.Max(lightness, 0), 1);
        Chroma = Math.Max(chroma, 0);
        double turned = hue % 1;
        Hue = turned < 0 ? turned + 1 : turned;
    }

    /// `color` as the eye measures it.
    internal PerceptualColor(BrandColor color) {
        ArgumentNullException.ThrowIfNull(color);
        var (lightness, a, b) = Oklab(color);
        this = new(lightness, double.Hypot(a, b), Math.Atan2(b, a) / (2 * Math.PI));
    }

    #endregion

    #region Actions - Measuring

    /// The most chroma sRGB holds at `lightness` and `hue`, a turn from 0 up to 1.
    internal static double MaximumChroma(double lightness, double hue) => HeldChroma(lightness, ChromaCeiling, hue);

    /// The lightness where `degrees` of hue is most vivid in sRGB, between the table's tens.
    internal static double CuspLightness(double degrees) {
        double turned = degrees % 360;
        double position = (turned < 0 ? turned + 360 : turned) / 10;
        int below = (int)position % CuspLightnesses.Length;
        int above = (below + 1) % CuspLightnesses.Length;
        return CuspLightnesses[below] + (CuspLightnesses[above] - CuspLightnesses[below]) * (position - Math.Floor(position));
    }

    /// Whether `degrees` of hue, from 0 up to 360, is one that turns to mud when dark.
    internal static bool IsWarm(double degrees) => degrees is >= FirstWarmDegree and <= LastWarmDegree;

    /// The signed shorter turn from one hue to another, in degrees.
    internal static double ShorterTurn(double start, double end) {
        double turn = (end - start) % 360;
        if (turn > 180) return turn - 360;
        return turn <= -180 ? turn + 360 : turn;
    }

    #endregion

    #region Actions - Blending

    /// The stops a gradient of <paramref name="colors"/> draws, evenly spaced, with stops
    /// between any two vivid neighbors whose hues stand far apart: a straight blend of far hues passes
    /// through gray, so those neighbors turn round the wheel in small steps instead, the short way
    /// unless that way crosses mud and the long way does not.
    internal static IReadOnlyList<(BrandColor Color, double Location)> BlendingStops(IReadOnlyList<BrandColor> colors) {
        ArgumentNullException.ThrowIfNull(colors);
        if (colors.Count < 2) return [.. colors.Select(color => (color, 0.0))];
        double span = 1.0 / (colors.Count - 1);
        List<(BrandColor Color, double Location)> stops = [(colors[0], 0)];
        for (int index = 0; index < colors.Count - 1; index++) {
            new PerceptualColor(colors[index]).AddTurningStops(new PerceptualColor(colors[index + 1]), index, span, stops);
            stops.Add((colors[index + 1], (index + 1) * span));
        }
        return stops;
    }

    /// Adds to `stops` the stops between this color and `end` when both are vivid and far apart in
    /// hue.
    private void AddTurningStops(PerceptualColor end, int index, double span, List<(BrandColor Color, double Location)> stops) {
        double turn = ShorterTurn(Degrees, end.Degrees);
        if (Chroma < BlendChroma || end.Chroma < BlendChroma || Math.Abs(turn) <= BlendTurn) return;
        double longWay = turn > 0 ? turn - 360 : turn + 360;
        if (CrossesMud(end, turn) && !CrossesMud(end, longWay)) turn = longWay;
        int steps = (int)Math.Ceiling(Math.Abs(turn) / BlendStep);
        for (int step = 1; step < steps; step++) {
            double fraction = (double)step / steps;
            double lightness = Lightness + (end.Lightness - Lightness) * fraction;
            double hue = (Degrees + turn * fraction) / 360;
            double chroma = Math.Min(Chroma + (end.Chroma - Chroma) * fraction, MaximumChroma(lightness, hue));
            stops.Add((new PerceptualColor(lightness, chroma, hue).Color, (index + fraction) * span));
        }
    }

    /// Whether turning from this color to `end` by `turn` degrees passes through mud.
    private bool CrossesMud(PerceptualColor end, double turn) {
        for (int sample = 1; sample < MudSamples; sample++) {
            double fraction = (double)sample / MudSamples;
            PerceptualColor between = new(Lightness + (end.Lightness - Lightness) * fraction, Chroma + (end.Chroma - Chroma) * fraction,
                (Degrees + turn * fraction) / 360);
            if (between.IsMuddy) return true;
        }
        return false;
    }

    #endregion

    #region Actions - Mixing

    /// The color `amount` of the way from `start` to `end`, mixed in OKLab, so the colors between
    /// change evenly to the eye.
    internal static BrandColor Mix(BrandColor start, BrandColor end, double amount) {
        var (startLightness, startA, startB) = Oklab(start);
        var (endLightness, endA, endB) = Oklab(end);
        double lightness = startLightness + (endLightness - startLightness) * amount;
        double a = startA + (endA - startA) * amount;
        double b = startB + (endB - startB) * amount;
        return Clamped(lightness, double.Hypot(a, b), Math.Atan2(b, a) / (2 * Math.PI));
    }

    #endregion

    #region Actions - Converting

    /// The most chroma up to `chroma` that sRGB holds at `lightness` and `hue`, found by halving.
    private static double HeldChroma(double lightness, double chroma, double hue) {
        double low = 0;
        double high = chroma;
        for (int step = 0; step < GamutSteps; step++) {
            double middle = (low + high) / 2;
            bool fits = Fitting(lightness, middle, hue) is not null;
            low = fits ? middle : low;
            high = fits ? high : middle;
        }
        return low;
    }

    /// The OKLab coordinates of an sRGB color.
    private static (double Lightness, double A, double B) Oklab(BrandColor color) {
        ArgumentNullException.ThrowIfNull(color);
        double red = Linear(color.Red);
        double green = Linear(color.Green);
        double blue = Linear(color.Blue);
        double l = Math.Cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue);
        double m = Math.Cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue);
        double s = Math.Cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue);
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s);
    }

    /// The linear sRGB channels of an OKLCH color, which may fall outside 0 through 1.
    private static (double Red, double Green, double Blue) LinearRgb(double lightness, double chroma, double hue) {
        double angle = hue * 2 * Math.PI;
        double a = chroma * Math.Cos(angle);
        double b = chroma * Math.Sin(angle);
        double l = Math.Pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3);
        double m = Math.Pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3);
        double s = Math.Pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3);
        return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
    }

    /// The sRGB color of an OKLCH color, or null when sRGB cannot hold it.
    private static BrandColor? Fitting(double lightness, double chroma, double hue) {
        var (red, green, blue) = LinearRgb(lightness, chroma, hue);
        return Holds(red) && Holds(green) && Holds(blue) ? Clamped(lightness, chroma, hue) : null;
    }

    /// Whether a linear channel lies within sRGB, allowing for rounding.
    private static bool Holds(double channel) => channel >= -GamutTolerance && channel <= 1 + GamutTolerance;

    /// The sRGB color of an OKLCH color, each channel held within 0 through 1.
    private static BrandColor Clamped(double lightness, double chroma, double hue) {
        var (red, green, blue) = LinearRgb(lightness, chroma, hue);
        return BrandColor.Clamping(Encoded(red), Encoded(green), Encoded(blue));
    }

    /// An sRGB channel made linear in light.
    internal static double Linear(double channel) => channel <= 0.04045 ? channel / 12.92 : Math.Pow((channel + 0.055) / 1.055, 2.4);

    /// A linear channel, held within 0 through 1, encoded in sRGB.
    private static double Encoded(double channel) {
        double held = Math.Min(Math.Max(channel, 0), 1);
        return held <= 0.0031308 ? 12.92 * held : 1.055 * Math.Pow(held, 1 / 2.4) - 0.055;
    }

    #endregion
}
