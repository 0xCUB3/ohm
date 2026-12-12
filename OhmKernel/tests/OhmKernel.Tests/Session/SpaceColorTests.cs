using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

using Xunit;
using Xunit.Abstractions;

namespace OhmKernel.Tests.Session;

/// Every device draws a Space's colors from the same rules, and the Mac's Swift is their
/// specification. `space-colors.json` holds what the Mac's own colour files answer, run with the swift
/// interpreter by the colour-goldens generator, for inputs its `recipe` describes; the inputs are
/// rebuilt here from that recipe, so the file holds only answers. Continuous values must agree within
/// 1e-9 and categorical ones exactly. The hue of a color with no chroma to speak of is the noise of
/// `atan2`, which no rule reads, so it is not compared.
public sealed partial class SpaceColorTests(ITestOutputHelper output) {
    #region Types

    /// The fixture's inputs, built from its recipe exactly as the generator builds them.
    private sealed class GoldenInputs {
        #region Variables

        internal List<BrandColor> Colors { get; } = [];
        internal Dictionary<string, (int Start, int End)> Blocks { get; } = [];
        internal List<(int First, int Second)> Pairs { get; } = [];
        internal List<int[]> Triples { get; } = [];

        /// A sum over every input that changes when any input does.
        internal double Checksum => Colors.Aggregate(0.0, (sum, color) => sum + color.Red + 2 * color.Green + 3 * color.Blue);

        #endregion

        #region Constructors

        internal GoldenInputs(JsonNode recipe) {
            var colors = recipe["colors"]!;
            int grid = colors["grid"]!.GetValue<int>();
            double last = grid - 1;
            Add("grid", [.. Enumerable.Range(0, grid * grid * grid)
                .Select(cell => new BrandColor(cell / (grid * grid) / last, cell / grid % grid / last, cell % grid / last))]);
            int greys = colors["greys"]!.GetValue<int>();
            Add("greys", [.. Enumerable.Range(0, greys).Select(step => (double)step / (greys - 1)).Select(level => new BrandColor(level, level, level))]);
            Add("extras", [.. colors["extras"]!.AsArray().Select(extra => Numbers(extra!)).Select(rgb => new BrandColor(rgb[0], rgb[1], rgb[2]))]);
            Add("tinctures", colors["tinctures"]!.GetValue<bool>() ? [.. Tincture.All.Select(tincture => tincture.Color)] : []);
            uint state = colors["random"]!["seed"]!.GetValue<uint>();
            double Next() {
                state = unchecked((state * 1_664_525u) + 1_013_904_223u);
                return state / 4_294_967_296.0;
            }
            Add("random", [.. Enumerable.Range(0, colors["random"]!["count"]!.GetValue<int>()).Select(_ => {
                double red = Next();
                double green = Next();
                double blue = Next();
                return new BrandColor(red, green, blue);
            })]);

            var pairs = recipe["pairs"]!;
            int every = pairs["every"]!.GetValue<int>();
            int stride = pairs["stride"]!.GetValue<int>();
            int offset = pairs["offset"]!.GetValue<int>();
            for (int index = 0; index < Colors.Count; index += every) Pairs.Add((index, ((stride * index) + offset) % Colors.Count));
            foreach (var name in pairs["neighbours"]!.AsArray().Select(name => name!.GetValue<string>())) {
                var (start, end) = Blocks[name];
                Pairs.AddRange(Enumerable.Range(start, end - start - 1).Select(index => (index, index + 1)));
            }

            var triples = recipe["triples"]!;
            int[] strides = Integers(triples["strides"]!);
            int[] offsets = Integers(triples["offsets"]!);
            Triples.AddRange(Enumerable.Range(0, triples["count"]!.GetValue<int>())
                .Select(step => strides.Zip(offsets, (factor, start) => ((factor * step) + start) % Colors.Count).ToArray()));
        }

        #endregion

        #region Mutators

        private void Add(string name, IReadOnlyList<BrandColor> colors) {
            Blocks[name] = (Colors.Count, Colors.Count + colors.Count);
            Colors.AddRange(colors);
        }

        #endregion
    }

    /// The comparisons one rule made: how many cases and values, the largest difference, and
    /// the first few that missed.
    private sealed class RuleTally(string name) {
        #region Variables

        internal string Name { get; } = name;
        internal int Cases { get; private set; }
        internal int Values { get; private set; }
        internal double LargestDifference { get; private set; }
        internal List<string> Misses { get; } = [];

        #endregion

        #region Actions - Comparing

        internal RuleTally Case() {
            Cases++;
            return this;
        }

        internal void Near(double expected, double actual, string where) {
            Values++;
            double difference = Math.Abs(expected - actual);
            LargestDifference = double.IsNaN(difference) ? double.PositiveInfinity : Math.Max(LargestDifference, difference);
            if (!(difference <= Tolerance)) Missed($"{where}: the Mac {expected:R}, the core {actual:R}");
        }

        internal void Near(IReadOnlyList<double> expected, IReadOnlyList<double> actual, string where) {
            Same(expected.Count, actual.Count, $"{where} count");
            for (int index = 0; index < Math.Min(expected.Count, actual.Count); index++) Near(expected[index], actual[index], $"{where}[{index}]");
        }

        internal void Same<T>(T expected, T actual, string where) {
            Values++;
            if (!EqualityComparer<T>.Default.Equals(expected, actual)) Missed($"{where}: the Mac {expected}, the core {actual}");
        }

        private void Missed(string miss) {
            if (Misses.Count < 12) Misses.Add(miss);
        }

        #endregion
    }

    #endregion

    #region Static Variables

    private const double Tolerance = 1e-9;

    /// Below this chroma a color's hue is `atan2` noise, which no rule reads.
    private const double HuelessChroma = 1e-6;

    private static readonly JsonObject Fixture =
        JsonNode.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Session", "Fixtures", "space-colors.json")))!.AsObject();

    private static readonly GoldenInputs Inputs = new(Fixture["recipe"]!);

    #endregion

    #region Actions - Tests

    /// The recipe rebuilds exactly the inputs the Mac's answers were worked out for.
    [Fact]
    public void TheRecipeRebuildsTheMacsInputs() {
        var inputs = Fixture["inputs"]!;
        Assert.Equal(inputs["colors"]!.GetValue<int>(), Inputs.Colors.Count);
        Assert.Equal(inputs["pairs"]!.GetValue<int>(), Inputs.Pairs.Count);
        Assert.Equal(inputs["triples"]!.GetValue<int>(), Inputs.Triples.Count);
        Assert.Equal(inputs["checksum"]!.GetValue<double>(), Inputs.Checksum, Tolerance);
        Assert.Equal(Inputs.Colors.Count, Rows("colors").Count);
        Assert.Equal(Inputs.Pairs.Count, Rows("pairs").Count);
        Assert.Equal(Inputs.Triples.Count, Rows("triples").Count);
    }

    /// Each color's OKLCH and its round trip, mud, shade, harmony run, WCAG luminance, the tone that
    /// reads over it, its dimmed color, and whether a near and a far neighbor match it.
    [Fact]
    public void EachColorMatchesTheMac() {
        RuleTally oklch = new("OKLCH"), roundTrip = new("OKLCH round trip"), mud = new("mud"), shade = new("shade"),
            run = new("harmony run"), luminance = new("WCAG luminance"), tone = new("tone over one color"),
            dimming = new("dimming"), matching = new("matching");
        var recipe = Fixture["recipe"]!["colors"]!;
        double[] amounts = Numbers(recipe["dimAmounts"]!);
        double[] near = Numbers(recipe["nearShift"]!);
        double[] far = Numbers(recipe["farShift"]!);
        var rows = Rows("colors");
        for (int index = 0; index < rows.Count; index++) {
            var row = rows[index]!.AsArray();
            var color = Inputs.Colors[index];
            string where = $"color {index} {color}";
            var perceived = color.Perceived;
            oklch.Case();
            oklch.Near(Number(row, 0), perceived.Lightness, $"{where} lightness");
            oklch.Near(Number(row, 1), perceived.Chroma, $"{where} chroma");
            if (Number(row, 1) >= HuelessChroma) oklch.Near(Number(row, 2), perceived.Hue, $"{where} hue");
            roundTrip.Case().Near(Slice(row, 3, 3), Channels(new PerceptualColor(perceived.Lightness, perceived.Chroma, perceived.Hue).Color), where);
            shade.Case().Near(Slice(row, 6, 3), Channels(ColorHarmony.Shade(color)), where);
            run.Case().Near(Slice(row, 9, 6), [.. ColorHarmony.Run(color).SelectMany(Channels)], where);
            luminance.Case().Near(Number(row, 15), color.WcagLuminance, where);
            dimming.Case().Near(Slice(row, 16, 3), Channels(color.Dimmed(amounts[index % amounts.Length])), where);
            string flags = row[19]!.GetValue<string>();
            mud.Case().Same(flags[0], Flag(perceived.IsMuddy), where);
            tone.Case().Same(flags[1], ToneLetter(color.TextTone), where);
            matching.Case().Same(flags[2], Flag(color.Matches(Shifted(color, near))), $"{where} near");
            matching.Same(flags[3], Flag(color.Matches(Shifted(color, far))), $"{where} far");
        }
        Report(oklch, roundTrip, mud, shade, run, luminance, tone, dimming, matching);
    }

    /// The sRGB color of OKLCH colors past what sRGB holds, the most chroma sRGB holds over a grid of
    /// lightnesses and hues, and the cusp lightness round and past the wheel.
    [Fact]
    public void GamutAndCuspMatchTheMac() {
        RuleTally fit = new("gamut fit"), chroma = new("maximum chroma"), cusp = new("cusp lightness");
        var recipe = Fixture["recipe"]!;
        var fits = Numbers(Fixture["fits"]!);
        var points = Numbers(recipe["fits"]!["lightnesses"]!).SelectMany(lightness => Numbers(recipe["fits"]!["chromas"]!)
            .SelectMany(chromaOfPoint => Numbers(recipe["fits"]!["hues"]!).Select(hue => (lightness, chromaOfPoint, hue)))).ToList();
        fit.Same(fits.Length, points.Count * 3, "fits count");
        foreach (var (point, index) in points.Select((point, index) => (point, index)))
            fit.Case().Near(fits[(index * 3)..((index * 3) + 3)], Channels(new PerceptualColor(point.lightness, point.chromaOfPoint, point.hue).Color),
                $"fit {point}");

        var grid = recipe["maximumChroma"]!;
        int lightnesses = grid["lightnesses"]!.GetValue<int>();
        int hues = grid["hues"]!.GetValue<int>();
        var most = Numbers(Fixture["maximumChroma"]!);
        chroma.Same(most.Length, lightnesses * hues, "maximum chroma count");
        for (int row = 0; row < lightnesses; row++) {
            for (int column = 0; column < hues; column++) {
                chroma.Case().Near(most[(row * hues) + column],
                    PerceptualColor.MaximumChroma((double)row / (lightnesses - 1), (double)column / hues), $"maximum chroma {row}, {column}");
            }
        }

        var sweep = recipe["cusps"]!;
        var cusps = Numbers(Fixture["cusps"]!);
        cusp.Same(cusps.Length, sweep["count"]!.GetValue<int>(), "cusp count");
        for (int step = 0; step < cusps.Length; step++) {
            double degrees = sweep["from"]!.GetValue<double>() + (step * sweep["step"]!.GetValue<double>());
            cusp.Case().Near(cusps[step], PerceptualColor.CuspLightness(degrees), $"cusp at {degrees}°");
        }
        Report(fit, chroma, cusp);
    }

    /// Two colors mixed in OKLab, the third the harmony adds after them, their WCAG contrast, whether
    /// they match, and the stops a gradient of the two draws.
    [Fact]
    public void PairsMatchTheMac() {
        RuleTally mix = new("OKLab mix"), third = new("harmony third"), contrast = new("WCAG contrast"), matching = new("matching pairs"),
            stops = new("blending stops of pairs");
        double[] amounts = Numbers(Fixture["recipe"]!["pairs"]!["mixAmounts"]!);
        var rows = Rows("pairs");
        for (int index = 0; index < rows.Count; index++) {
            var row = rows[index]!.AsArray();
            var (first, second) = (Inputs.Colors[Inputs.Pairs[index].First], Inputs.Colors[Inputs.Pairs[index].Second]);
            string where = $"pair {index} {first} {second}";
            mix.Case().Near(Slice(row, 0, 3), Channels(PerceptualColor.Mix(first, second, amounts[index % amounts.Length])), where);
            third.Case().Near(Slice(row, 3, 3), Channels(ColorHarmony.Third(first, second)), where);
            contrast.Case().Near(Number(row, 6), BrandColor.Contrast(first.WcagLuminance, second.WcagLuminance), where);
            matching.Case().Same(row[7]!.GetValue<string>()[0], Flag(first.Matches(second)), where);
            CompareStops(stops, [first, second], Numbers(row[8]!), where);
        }
        Report(mix, third, contrast, matching, stops);
    }

    /// The stops a gradient of three colors draws, and the APCA text tone over the three at several
    /// strengths and readability fades, over a window whose own text reads light and one whose reads dark.
    [Fact]
    public void TriplesMatchTheMac() {
        RuleTally stops = new("blending stops of triples"), tone = new("APCA tone of a palette");
        var recipe = Fixture["recipe"]!["tones"]!;
        var rows = Rows("triples");
        for (int index = 0; index < rows.Count; index++) {
            var row = rows[index]!.AsArray();
            BrandColor[] colors = [.. Inputs.Triples[index].Select(color => Inputs.Colors[color])];
            string where = $"triple {index} {string.Join(' ', colors.Select(color => color.ToString()))}";
            ColorPalette palette = new(colors);
            StringBuilder tones = new();
            foreach (double fade in Numbers(recipe["fades"]!))
                foreach (double strength in Numbers(recipe["strengths"]!))
                    foreach (var window in SpaceTextTone.All) tones.Append(ToneLetter(palette.TextTone(strength, fade, window)));
            string expected = row[0]!.GetValue<string>();
            tone.Case();
            foreach (var (letter, position) in expected.Select((letter, position) => (letter, position)))
                tone.Same(letter, position < tones.Length ? tones[position] : ' ', $"{where} tone {position}");
            tone.Same(expected.Length, tones.Length, $"{where} tone count");
            CompareStops(stops, colors, Numbers(row[1]!), where);
        }
        Report(stops, tone);
    }

    #endregion

    #region Actions - Comparing

    /// Compares the stops the core blends `colors` with against the Mac's: the colors' own stops at
    /// even fractions, and between them the turning stops the fixture lists, four values each.
    private static void CompareStops(RuleTally tally, IReadOnlyList<BrandColor> colors, double[] turning, string where) {
        double span = 1.0 / (colors.Count - 1);
        var blended = PerceptualColor.BlendingStops(colors);
        bool IsOwn((BrandColor Color, double Location) stop) =>
            Enumerable.Range(0, colors.Count).Any(index => stop.Location == index * span && stop.Color == colors[index]);
        tally.Case().Same(colors.Count, blended.Count(IsOwn), $"{where} own stops");
        tally.Near(turning, [.. blended.Where(stop => !IsOwn(stop)).SelectMany(stop => Channels(stop.Color).Append(stop.Location))], where);
    }

    private void Report(params RuleTally[] tallies) {
        foreach (var tally in tallies) {
            output.WriteLine(string.Create(CultureInfo.InvariantCulture,
                $"{tally.Name}: {tally.Cases} cases, {tally.Values} values, largest difference {tally.LargestDifference:G3}"));
        }
        var misses = tallies.SelectMany(tally => tally.Misses.Select(miss => $"{tally.Name}: {miss}")).ToList();
        Assert.True(misses.Count == 0, string.Join('\n', misses));
    }

    #endregion

    #region Actions - Reading

    private static JsonArray Rows(string section) => Fixture[section]!.AsArray();

    private static double Number(JsonArray row, int index) => row[index]!.GetValue<double>();

    private static double[] Slice(JsonArray row, int start, int count) => [.. Enumerable.Range(start, count).Select(index => Number(row, index))];

    private static double[] Numbers(JsonNode node) => [.. node.AsArray().Select(value => value!.GetValue<double>())];

    private static int[] Integers(JsonNode node) => [.. node.AsArray().Select(value => value!.GetValue<int>())];

    private static double[] Channels(BrandColor color) => [color.Red, color.Green, color.Blue];

    /// `color` with `shift` added to its channels, held nowhere.
    private static BrandColor Shifted(BrandColor color, double[] shift) => new(color.Red + shift[0], color.Green + shift[1], color.Blue + shift[2]);

    private static char Flag(bool value) => value ? '1' : '0';

    private static char ToneLetter(SpaceTextTone tone) => tone.ReadsLight ? 'L' : 'D';

    #endregion
}
