using System.Reflection;
using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests.Session;

/// The questions a platform asks about colors match the Mac's answers: a favicon's ring and
/// prominent colors from the Mac's `BrowserFaviconPaletteExtractor` and `BrowserTabIconAccent`, the
/// color Add Color puts in a gradient from the Mac's `OhmColorStops` (over the tolerance-patched
/// harmony, as the arithmetic cases), the popover's spectrum from `OhmColorPopover`, the setup room
/// from `BrowserSetupPaperRoom`, and every Space's paint in a dimmed dark window from
/// `SpaceBranding+ColorScheme`, asked through a Space as a platform asks. Each is asked through its
/// query, so the query's own answer is what is compared. The favicons are drawn here from the
/// recipe, as the generator draws them for the Mac.
public sealed partial class SpaceColorTests {
    #region Actions - Tests

    /// The ring a pinned tab draws round each synthetic favicon, with and without a site theme, and
    /// the icon's prominent colors, in exact 8-bit values and within the tolerance.
    [Fact]
    public void FaviconColorsMatchTheMac() {
        RuleTally drawing = new("favicon drawing"), rings = new("favicon rings"), prominent = new("favicon prominent colors");
        var recipe = Fixture["recipe"]!["favicons"]!;
        var designs = recipe["designs"]!.AsArray();
        var sizes = recipe["sizes"]!.AsArray();
        uint seed = recipe["seed"]!.GetValue<uint>();
        List<TabIconAccent?> themes = [.. recipe["themes"]!.AsArray().Select(theme =>
            theme is null ? null : new TabIconAccent(Number(theme.AsArray(), 0), Number(theme.AsArray(), 1), Number(theme.AsArray(), 2)))];
        var rows = Rows("favicons");
        Assert.Equal(designs.Count * sizes.Count, rows.Count);
        StandaloneAnswers answers = new();
        for (int index = 0; index < rows.Count; index++) {
            var row = rows[index]!.AsArray();
            var size = Integers(sizes[index / designs.Count]!);
            var design = designs[index % designs.Count]!;
            string where = $"icon {index} ({design["name"]}, {size[0]}×{size[1]})";
            byte[] pixels = Icon(design, size[0], size[1], seed, index);
            drawing.Case().Same(row[0]!.GetValue<long>(), Checksum(pixels), $"{where} pixels");
            var expectedRings = row[1]!.AsArray();
            var expectedProminent = row[2]!.AsArray();
            for (int theme = 0; theme < themes.Count; theme++) {
                var palette = answers.Query(new FaviconColors(pixels, size[0], size[1], themes[theme]));
                CompareAccent(rings.Case(), expectedRings[theme], palette.Ring, $"{where} theme {theme} ring");
                prominent.Case().Same(expectedProminent.Count, palette.Prominent.Count, $"{where} theme {theme} prominent count");
                foreach (var (expected, actual) in expectedProminent.Zip(palette.Prominent))
                    CompareAccent(prominent, expected, actual, $"{where} theme {theme} prominent");
            }
        }
        Report(drawing, rings, prominent);
    }

    /// Adding a color to a gradient: a second beside one color, a third that reruns Ohm's run while
    /// Ohm's second stays, nothing past three, a third after the person moves the second, and a
    /// third after two colors the person placed, each fill's colors, kind and direction.
    [Fact]
    public void AddingAColorMatchesTheMac() {
        RuleTally adding = new("adding a color");
        var recipe = Fixture["recipe"]!["chains"]!;
        int stride = recipe["stride"]!.GetValue<int>();
        int offset = recipe["offset"]!.GetValue<int>();
        int movedOffset = recipe["movedOffset"]!.GetValue<int>();
        string[] kinds = [.. recipe["kinds"]!.AsArray().Select(kind => kind!.GetValue<string>())];
        double[] degrees = Numbers(recipe["degrees"]!);
        var rows = Rows("chains");
        Assert.Equal(recipe["count"]!.GetValue<int>(), rows.Count);
        StandaloneAnswers answers = new();
        for (int chain = 0; chain < rows.Count; chain++) {
            var row = rows[chain]!.AsArray();
            var first = Inputs.Colors[((stride * chain) + offset) % Inputs.Colors.Count];
            var moved = Inputs.Colors[((stride * chain) + offset + movedOffset) % Inputs.Colors.Count];
            ColorFill one = new([first], SpaceGradientKind.Named(kinds[chain % kinds.Length])!, degrees[chain % degrees.Length]);
            string where = $"chain {chain} from {first}";
            var two = answers.Query(new HarmonizedFill(one, OhmPlacedSecond: false));
            adding.Case().Same(two, answers.Query(new HarmonizedFill(one, OhmPlacedSecond: true)), $"{where}: a second whoever placed it");
            var three = answers.Query(new HarmonizedFill(two, OhmPlacedSecond: true));
            var full = answers.Query(new HarmonizedFill(three, OhmPlacedSecond: true));
            adding.Same(full, answers.Query(new HarmonizedFill(three, OhmPlacedSecond: false)), $"{where}: nothing past three");
            var movedThird = answers.Query(new HarmonizedFill(two with { Colors = [first, moved] }, OhmPlacedSecond: false));
            var ownThird = answers.Query(new HarmonizedFill(one with { Colors = [moved, first] }, OhmPlacedSecond: false));
            ColorFill[] made = [two, three, full, movedThird, ownThird];
            string[] steps = ["second", "third from Ohm's run", "past three", "third after a moved second", "third after two placed"];
            for (int step = 0; step < made.Length; step++) {
                var golden = row[step]!.AsArray();
                adding.Near(Numbers(golden[0]!), [.. made[step].Colors.SelectMany(Channels)], $"{where}, {steps[step]} colors");
                adding.Same(golden[1]!.GetValue<string>(), made[step].Kind.Name, $"{where}, {steps[step]} kind");
                adding.Near(Number(golden, 2), made[step].Degrees, $"{where}, {steps[step]} degrees");
            }
        }
        Report(adding);
    }

    /// The popover's twelve spectrum hues, in order: their titles and colors.
    [Fact]
    public void TheSpectrumMatchesTheMac() {
        RuleTally spectrum = new("spectrum");
        var rows = Rows("spectrum");
        spectrum.Same(rows.Count, SpectrumHue.All.Count, "count");
        foreach (var (row, hue) in rows.Select(row => row!.AsArray()).Zip(SpectrumHue.All)) {
            spectrum.Case().Same(row[0]!.GetValue<string>(), hue.Title, $"{hue.Name} title");
            spectrum.Near(Slice(row, 1, 3), Channels(hue.Color), $"{hue.Name} color");
        }
        Report(spectrum);
    }

    /// The setup room for no look and for every house's look as it ships and with a gradient theme,
    /// over parchment and over slate, each drawn fill whole, its dense stops included.
    [Fact]
    public void TheSetupRoomMatchesTheMac() {
        RuleTally rooms = new("setup rooms"), drawn = new("setup room drawing");
        HashSet<int> compared = [];
        StandaloneAnswers answers = new();
        foreach (var row in Rows("rooms").Select(row => row!.AsArray())) {
            int look = row[0]!.GetValue<int>();
            var (name, branding) = look < 0 ? ("no look", (SpaceBranding?)null) : Looks.Value.Looks[look];
            var room = answers.Query(new SetupRoom(branding));
            CompareFills(rooms, drawn, compared, [row[1]!.GetValue<int>(), row[2]!.GetValue<int>()], [room.OverParchment, room.OverSlate],
                $"{name} room", table: "roomFills");
        }
        Assert.Equal(Rows("roomFills").Count, compared.Count);
        Report(rooms, drawn);
    }

    /// Every golden look, set on a Space as a person sets it, and asked for through
    /// <see cref="DimmedSpaces"/> with the device dimming Space colors each amount the recipe names: its
    /// wells, slots and ohm entries, its primary color and its three tones, against the Mac's
    /// `appearing(in: .dark, dimming:)` of the look as the Space keeps it.
    [Fact]
    public void DimmedSpacesMatchTheMac() {
        RuleTally dimmed = new("dimmed spaces");
        double[] amounts = Numbers(Fixture["recipe"]!["looks"]!["dimAmounts"]!);
        var looks = Looks.Value.Looks;
        Assert.Equal(Fixture["inputs"]!["keptLookChecksum"]!.GetValue<double>(),
            looks.Select((look, index) => (index + 1) * Sum(SpaceBranding.Normalized(look.Look))).Sum(), Tolerance);
        var rows = Rows("dimmedSpaces");
        Assert.Equal(looks.Count * amounts.Length, rows.Count);
        using var app = new OhmApp();
        var workspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
        var space = app.Workspace(workspace).Current.Spaces[0].Id;
        for (int amount = 0; amount < amounts.Length; amount++) {
            app.Send(new SetAppearanceNumber(AppearanceNumber.DarkSpaceDimming, amounts[amount]));
            for (int index = 0; index < looks.Count; index++) {
                var (name, look) = looks[index];
                app.Send(new SetSpaceBranding(workspace, space, look));
                var paint = app.Query(new DimmedSpaces(workspace)).Spaces.Single(dimmedSpace => dimmedSpace.SpaceId == space).Paint;
                var row = rows[(index * amounts.Length) + amount]!.AsArray();
                string where = $"{name} dimmed {amounts[amount]}";
                CompareDimmedFills(dimmed.Case(), Integers(row[0]!), paint.Wells, $"{where} wells");
                CompareDimmedFills(dimmed, Integers(row[1]!), paint.Slots, $"{where} slots");
                CompareDimmedFills(dimmed, Integers(row[2]!), paint.OhmEntries, $"{where} ohm entries");
                dimmed.Near(Numbers(row[3]!), Channels(paint.Primary), $"{where} primary");
                string tones = row[4]!.GetValue<string>();
                dimmed.Same(tones[0], ToneLetter(paint.ToneOverPrimary), $"{where} over the primary color");
                dimmed.Same(tones[1], ToneLetter(paint.ToneInLightWindow), $"{where} in a light window");
                dimmed.Same(tones[2], ToneLetter(paint.ToneInDarkWindow), $"{where} in a dark window");
            }
        }
        Report(dimmed);
    }

    /// Moving the device's dark dimming publishes a change the dimmed-Spaces question declares, so a
    /// platform holding its answer asks again, and the answer it then gets is dimmed.
    [Fact]
    public void DimmedSpacesRefreshWhenTheDimmingMoves() {
        using var app = new OhmApp();
        var workspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
        var before = app.Query(new DimmedSpaces(workspace)).Spaces[0];
        Assert.Equal(app.Workspace(workspace).Current.Spaces[0].Settings.Paint.Primary, before.Paint.Primary);

        var changes = app.Send(new SetAppearanceNumber(AppearanceNumber.DarkSpaceDimming, 0.6));

        Assert.Contains(Assert.Single(changes.OfType<DeviceAppearanceChanged>()).GetType(), DeclaredRefreshes());
        var after = app.Query(new DimmedSpaces(workspace)).Spaces[0];
        Assert.Equal(before.SpaceId, after.SpaceId);
        var look = app.Workspace(workspace).Current.Spaces[0].Settings.Look;
        Assert.Equal(look.Appearing(0.6).PrimaryColor, after.Paint.Primary);
        Assert.NotEqual(before.Paint.Primary, after.Paint.Primary);
    }

    /// Changing a Space's look publishes a change the dimmed-Spaces question declares, and the answer
    /// it then gets is the new look's, dimmed.
    [Fact]
    public void DimmedSpacesRefreshWhenALookChanges() {
        using var app = new OhmApp();
        var workspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
        app.Send(new SetAppearanceNumber(AppearanceNumber.DarkSpaceDimming, 0.35));
        var space = app.Workspace(workspace).Current.Spaces[0].Id;
        var before = app.Query(new DimmedSpaces(workspace)).Spaces.Single(dimmedSpace => dimmedSpace.SpaceId == space);
        var look = SpaceHouse.Dragon.Look;

        var changes = app.Send(new SetSpaceBranding(workspace, space, look));

        Assert.Contains(Assert.Single(changes.OfType<SpaceSettingsChanged>()).GetType(), DeclaredRefreshes());
        var after = app.Query(new DimmedSpaces(workspace)).Spaces.Single(dimmedSpace => dimmedSpace.SpaceId == space);
        Assert.Equal(SpaceBranding.Normalized(look).Appearing(0.35).PrimaryColor, after.Paint.Primary);
        Assert.NotEqual(before.Paint.Primary, after.Paint.Primary);
    }

    #endregion

    #region Actions - Comparing

    /// Compares an icon color with the Mac's, null or its 8-bit channels exactly and its channels
    /// within the tolerance.
    private static void CompareAccent(RuleTally tally, JsonNode? expected, TabIconAccent? actual, string where) {
        tally.Same(expected is null, actual is null, $"{where} presence");
        if (expected is null || actual is null) return;
        double[] channels = [actual.Red, actual.Green, actual.Blue];
        foreach (var (golden, channel) in Integers(expected[0]!).Zip(channels)) tally.Same(golden, Byte(channel), $"{where} 8-bit");
        tally.Near(Numbers(expected[1]!), channels, where);
    }

    /// Compares each fill of a dimmed look with the fixture's row for it: its colors, kind, direction,
    /// what a well calls it and the tone over its first color.
    private static void CompareDimmedFills(RuleTally tally, int[] expected, IReadOnlyList<DrawnFill> actual, string where) {
        var fills = Rows("dimmedFills");
        tally.Same(expected.Length, actual.Count, $"{where} count");
        foreach (var (index, drawn) in expected.Zip(actual)) {
            var row = fills[index]!.AsArray();
            string at = $"{where} (fill {index})";
            tally.Near(Numbers(row[0]!), [.. drawn.Picked.Colors.SelectMany(Channels)], $"{at} colors");
            tally.Same(row[1]!.GetValue<string>(), drawn.Picked.Kind.Name, $"{at} kind");
            tally.Near(Number(row, 2), drawn.Picked.Degrees, $"{at} degrees");
            string facts = row[3]!.GetValue<string>();
            tally.Same(facts[0] == 'G' ? FillLabel.Gradient : FillLabel.Color, drawn.Label, $"{at} label");
            tally.Same(facts[1], ToneLetter(drawn.TextTone), $"{at} tone");
        }
    }

    /// The changes the dimmed-Spaces question declares refresh it.
    private static IReadOnlyList<Type> DeclaredRefreshes() => typeof(DimmedSpaces).GetCustomAttribute<RefreshedByAttribute>()!.Changes;

    #endregion

    #region Actions - Drawing

    /// The favicon `design` describes, `width` by `height`, drawn as the generator draws it for
    /// the Mac: the background, then each layer where its disc, rectangle or checks cover the pixel,
    /// every channel random for a noise design, and each channel jittered by up to `noise` either way,
    /// from a 32-bit linear congruential generator seeded by `seed` and the icon's index.
    private static byte[] Icon(JsonNode design, int width, int height, uint seed, int index) {
        uint state = unchecked(seed + ((uint)index * 7919u));
        int Next() {
            state = unchecked((state * 1_664_525u) + 1_013_904_223u);
            return (int)(state >> 24);
        }
        int[] background = Integers(design["background"]!);
        var layers = design["layers"]?.AsArray() ?? [];
        bool random = design["random"]?.GetValue<bool>() ?? false;
        int noise = design["noise"]?.GetValue<int>() ?? 0;
        int side = Math.Min(width, height);
        List<byte> pixels = [];
        for (int y = 0; y < height; y++) {
            for (int x = 0; x < width; x++) {
                int[] pixel = background;
                foreach (var layer in layers) {
                    if (Covers(layer!, x, y, width, height, side)) pixel = Integers(layer!["color"]!);
                }
                if (random) pixel = [Next(), Next(), Next(), 255];
                pixel = [.. pixel];
                for (int channel = 0; channel < 3 && noise > 0; channel++)
                    pixel[channel] = Math.Clamp(pixel[channel] + (Next() % ((2 * noise) + 1)) - noise, 0, 255);
                pixels.AddRange(pixel.Select(value => (byte)value));
            }
        }
        return [.. pixels];
    }

    /// Whether `layer`'s shape covers the pixel at `x`, `y`: a centered disc whose diameter is a share
    /// of the shorter `side`, a rectangle in shares of the icon, or alternate checks.
    private static bool Covers(JsonNode layer, int x, int y, int width, int height, int side) {
        bool covers = false;
        if (layer["disc"] is { } disc) {
            int dx = (2 * x) + 1 - width;
            int dy = (2 * y) + 1 - height;
            int diameter = disc.GetValue<int>() * side;
            covers = 10_000 * ((dx * dx) + (dy * dy)) <= diameter * diameter;
        }
        if (layer["rect"] is { } rectangle) {
            int[] at = Integers(rectangle);
            covers = 100 * x >= at[0] * width && 100 * x < at[2] * width && 100 * y >= at[1] * height && 100 * y < at[3] * height;
        }
        if (layer["checker"] is { } checker) {
            int cell = checker.GetValue<int>();
            covers = ((x / cell) + (y / cell)) % 2 == 0;
        }
        return covers;
    }

    /// The sum the generator records for an icon's pixels, so the test knows it drew the same icon.
    private static long Checksum(byte[] pixels) => pixels.Aggregate(0L, (sum, value) => ((sum * 31) + value) % 1_000_000_007);

    /// A channel as an 8-bit value, rounded half away from zero as Swift's `rounded()` does.
    private static int Byte(double channel) => (int)Math.Round(channel * 255, MidpointRounding.AwayFromZero);

    #endregion
}
