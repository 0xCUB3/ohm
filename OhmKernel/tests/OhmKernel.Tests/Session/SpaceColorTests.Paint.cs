using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Native;

using Xunit;

namespace OhmKernel.Tests.Session;

/// A Space's paint, as every device draws it, matches the Mac's: the fixture holds what the
/// Mac's `SpaceBranding+Fill`, `+Colors` and `+ColorScheme` answer for every golden look, each fill it
/// names with the colour halfway along it and the dense stops or sweep the desktop's `space-fills.ts`
/// draws it with, what setting each well does to a look, and which page colors the Mac takes as
/// distinctive. The looks come from `GoldenLooks`, which the generator compiles too.
public sealed partial class SpaceColorTests {
    #region Static Variables

    /// The golden looks, built once the fixture is read.
    private static readonly Lazy<GoldenLooks> Looks = new(() => new(Fixture["recipe"]!));

    #endregion

    #region Actions - Tests

    /// Every golden look's wells, palette slots and ohm entries as drawn fills, the colors its sidebar
    /// paints, its primary color, the tone over that and its text tone over a light and a dark window,
    /// and the same look dimmed in a dark window: its colors, fade and tones.
    [Fact]
    public void EachLooksPaintMatchesTheMac() {
        RuleTally wells = new("wells"), slots = new("palette slots"), entries = new("ohm entries"), drawn = new("drawn fills"),
            painted = new("painted colors"), primary = new("primary color"), tones = new("text tones"), dimmed = new("dimmed looks");
        var looks = Looks.Value.Looks;
        var inputs = Fixture["inputs"]!;
        Assert.Equal(inputs["looks"]!.GetValue<int>(), looks.Count);
        Assert.Equal(inputs["lookChecksum"]!.GetValue<double>(), looks.Select((look, index) => (index + 1) * Sum(look.Look)).Sum(), Tolerance);
        double[] amounts = Numbers(Fixture["recipe"]!["looks"]!["dimAmounts"]!);
        var rows = Rows("looks");
        Assert.Equal(looks.Count, rows.Count);
        HashSet<int> compared = [];
        for (int index = 0; index < rows.Count; index++) {
            var row = rows[index]!.AsArray();
            var (name, look) = looks[index];
            var paint = look.Paint();
            CompareFills(wells, drawn, compared, Integers(row[0]!), paint.Wells, $"{name} wells");
            CompareFills(slots, drawn, compared, Integers(row[1]!), paint.Slots, $"{name} slots");
            CompareFills(entries, drawn, compared, Integers(row[2]!), paint.OhmEntries, $"{name} ohm entries");
            painted.Case().Near(Numbers(row[3]!), [.. look.PaintedColors.SelectMany(Channels)], name);
            primary.Case().Near(Numbers(row[4]!), Channels(paint.Primary), name);
            string expected = row[5]!.GetValue<string>();
            tones.Case().Same(expected[0], ToneLetter(paint.ToneOverPrimary), $"{name} over the primary color");
            tones.Same(expected[1], ToneLetter(paint.ToneInLightWindow), $"{name} in a light window");
            tones.Same(expected[2], ToneLetter(paint.ToneInDarkWindow), $"{name} in a dark window");
            for (int dimming = 0; dimming < amounts.Length; dimming++) {
                var shown = look.Appearing(amounts[dimming]);
                var golden = row[6 + dimming]!.AsArray();
                string where = $"{name} dimmed {amounts[dimming]}";
                dimmed.Case().Near(Numbers(golden[0]!), [.. shown.Colors.Colors.SelectMany(Channels)], $"{where} colors");
                dimmed.Near(Number(golden, 1), shown.ReadabilityFade, $"{where} fade");
                string shownTones = golden[2]!.GetValue<string>();
                dimmed.Same(shownTones[0], ToneLetter(shown.TextTone(SpaceTextTone.Dark)), $"{where} in a light window");
                dimmed.Same(shownTones[1], ToneLetter(shown.TextTone(SpaceTextTone.Light)), $"{where} in a dark window");
            }
        }
        Assert.Equal(Rows("fills").Count, compared.Count);
        Report(wells, slots, entries, drawn, painted, primary, tones, dimmed);
    }

    /// Setting each well of the golden looks the recipe names to one of its fills: the palette, the
    /// gradients its colors run into, the sidebar's mode and pattern, and whether the icon keeps a color
    /// of its own.
    [Fact]
    public void SettingAWellMatchesTheMac() {
        RuleTally setting = new("setting a well");
        var choices = Fixture["recipe"]!["looks"]!["settings"]!["fills"]!.AsArray().Select(choice => new ColorFill(
            [.. choice!["colors"]!.AsArray().Select(color => Color(color!))],
            SpaceGradientKind.Named(choice["kind"]?.GetValue<string>()) ?? SpaceGradientKind.Linear, choice["angle"]!.GetValue<double>())).ToList();
        foreach (var row in Rows("wellSettings").Select(row => row!.AsArray())) {
            var (name, look) = Looks.Value.Looks[row[0]!.GetValue<int>()];
            var well = SpaceWell.All.Single(well => well.Slot == row[1]!.GetValue<int>());
            var set = well.Setting(look, choices[row[2]!.GetValue<int>()]);
            string where = $"{name}, {well.Name} set to fill {row[2]}";
            setting.Case().Near(Numbers(row[3]!), [.. set.Colors.Colors.SelectMany(Channels)], $"{where} colors");
            CompareGradients(setting, row[4], set.ColorGradients, $"{where} gradients");
            setting.Same(row[5]!.GetValue<string>(), set.ThemeMode.Name, $"{where} theme");
            setting.Same(row[6]!.GetValue<string>(), set.BannerPattern.Name, $"{where} pattern");
            string flags = row[7]!.GetValue<string>();
            setting.Same(flags[0], Flag(set.SymbolColor is not null), $"{where} icon color");
            setting.Same(flags[1], Flag(set.SymbolGradient is not null), $"{where} icon gradient");
            setting.Same(flags[2], set.HasCustomAppearance is { } custom ? Flag(custom) : '-', $"{where} custom appearance");
        }
        Report(setting);
    }

    /// Whether the Mac takes each input color, declared by a page as its theme, as distinctive enough to
    /// stand for its tab.
    [Fact]
    public void DistinctivePageColorsMatchTheMac() {
        RuleTally distinctive = new("distinctive page colors");
        string flags = Fixture["iconAccents"]!.GetValue<string>();
        distinctive.Same(Inputs.Colors.Count, flags.Length, "count");
        foreach (var (color, index) in Inputs.Colors.Select((color, index) => (color, index)))
            distinctive.Case().Same(flags[index], Flag(new TabIconAccent(color.Red, color.Green, color.Blue).IsDistinctive), $"color {index} {color}");
        Report(distinctive);
    }

    /// A Space whose look is set through the intent publishes, with its settings, the paint the look it
    /// keeps works out, on the wire every platform reads.
    [Fact]
    public void ASpacePublishesThePaintOfTheLookItKeeps() {
        using var app = new OhmApp();
        var workspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
        var space = app.Workspace(workspace).Current.Spaces[0].Id;
        var look = Looks.Value.Looks.Single(look => look.Name == "lion, ohm palette of its own").Look;

        var published = Assert.Single(app.Send(new SetSpaceBranding(workspace, space, look)).OfType<SpaceSettingsChanged>());

        byte[] expected = Encoded(writer => ContractCodec.WriteSpacePaint(writer, SpaceBranding.Normalized(look).Paint()));
        Assert.Equal(expected, Encoded(writer => ContractCodec.WriteSpacePaint(writer, published.Settings.Paint)));
        Assert.True(Encoded(writer => ContractCodec.WriteChange(writer, published)).AsSpan().IndexOf(expected) >= 0,
            "The change the core publishes carries the paint.");
    }

    #endregion

    #region Actions - Comparing

    /// Compares each fill a look draws with the row for it in the fixture's `table`, and the first time
    /// a row is named, how the fill draws.
    private static void CompareFills(RuleTally tally, RuleTally drawnTally, HashSet<int> compared, int[] expected,
        IReadOnlyList<DrawnFill> actual, string where, string table = "fills") {
        var fills = Rows(table);
        tally.Case().Same(expected.Length, actual.Count, $"{where} count");
        for (int index = 0; index < Math.Min(expected.Length, actual.Count); index++) {
            var row = fills[expected[index]]!.AsArray();
            var drawn = actual[index];
            string at = $"{where}[{index}] (fill {expected[index]})";
            tally.Near(Numbers(row[0]!), [.. drawn.Picked.Colors.SelectMany(Channels)], $"{at} colors");
            tally.Same(row[1]!.GetValue<string>(), drawn.Picked.Kind.Name, $"{at} kind");
            tally.Near(Number(row, 2), drawn.Picked.Degrees, $"{at} degrees");
            if (!compared.Add(expected[index])) continue;
            string facts = row[3]!.GetValue<string>();
            drawnTally.Case().Same(facts[0] == 'G' ? FillLabel.Gradient : FillLabel.Color, drawn.Label, $"{at} label");
            drawnTally.Same(facts[1], ToneLetter(drawn.TextTone), $"{at} tone");
            drawnTally.Near(Numbers(row[4]!), Channels(drawn.Middle), $"{at} middle");
            var (kind, values) = Rendered(drawn);
            drawnTally.Same(facts[0] == 'G' ? row[1]!.GetValue<string>() : "solid", kind, $"{at} case");
            drawnTally.Near(Numbers(row[5]!), values, $"{at} {kind} drawing");
        }
    }

    /// Compares the gradients a palette's colors run into with the fixture's, each its colors, kind and
    /// angle, or none.
    private static void CompareGradients(RuleTally tally, JsonNode? expected, PaletteGradients? actual, string where) {
        tally.Same(expected is null, actual is null, $"{where} presence");
        if (expected is null || actual is null) return;
        var slots = expected.AsArray();
        tally.Same(slots.Count, actual.Slots.Count, $"{where} count");
        foreach (var (slot, gradient) in slots.Zip(actual.Slots)) {
            tally.Near(Numbers(slot![0]!), [.. gradient.Colors.Colors.SelectMany(Channels)], $"{where} colors");
            tally.Same(slot[1]?.GetValue<string>(), gradient.Kind?.Name, $"{where} kind");
            tally.Near(Number(slot.AsArray(), 2), gradient.Angle, $"{where} angle");
        }
    }

    /// The case a drawn fill is and the values its renderer reads beyond what every case carries: a
    /// gradient's stops, each its color and location, or an angular one's sweep. The fixture names the
    /// case it expects, so this reads each case's own fields.
    private static (string Kind, double[] Values) Rendered(DrawnFill drawn) => drawn switch {
        SolidDrawnFill => ("solid", []),
        LinearDrawnFill linear => ("linear", [.. linear.Stops.SelectMany(Stop)]),
        RadialDrawnFill radial => ("radial", [.. radial.Stops.SelectMany(Stop)]),
        AngularDrawnFill angular => ("angular", [.. angular.Sweep.SelectMany(Channels)]),
        _ => throw new ArgumentOutOfRangeException(nameof(drawn), drawn, "Not a case of DrawnFill.")
    };

    private static double[] Stop(DrawnStop stop) => [.. Channels(stop.Color), stop.Location];

    #endregion

    #region Actions - Reading

    /// The sum of every number a look holds, as the generator sums the looks it hands the Mac.
    private static double Sum(SpaceBranding look) => Sum(look.Colors.Colors) + Sum(look.ColorGradients) + look.GradientAngle
        + look.BannerStrength + look.ReadabilityFade + look.TextureStrength + (look.SymbolColor is { } symbol ? Sum([symbol]) : 0)
        + (look.SymbolGradient is { } gradient ? Sum(gradient) : 0) + Sum(look.Ohm.Palette?.Colors ?? [])
        + Sum(look.Ohm.PaletteGradients) + look.Ohm.BackplateColorIndex + look.Ohm.SecondaryFieldColorIndex
        + look.Ohm.OrdinaryColorIndex + look.Ohm.TrimColorIndex + look.Ohm.SymbolColorIndex + look.Ohm.EdgeColorIndex
        + look.Ohm.EdgeWidth + look.Ohm.DivisionCount + look.Ohm.TrimWeight + look.Ohm.ChargeScale;

    private static double Sum(IEnumerable<BrandColor> colors) => colors.Sum(color => color.Red + color.Green + color.Blue + color.Alpha);

    private static double Sum(BrandGradient gradient) => Sum(gradient.Colors.Colors) + gradient.Angle;

    private static double Sum(PaletteGradients? gradients) => gradients?.Slots.Sum(Sum) ?? 0;

    private static BrandColor Color(JsonNode color) => new(Number(color.AsArray(), 0), Number(color.AsArray(), 1), Number(color.AsArray(), 2));

    private static byte[] Encoded(Action<WireWriter> write) {
        var writer = new WireWriter();
        write(writer);
        return writer.WrittenSpan.ToArray();
    }

    #endregion
}
