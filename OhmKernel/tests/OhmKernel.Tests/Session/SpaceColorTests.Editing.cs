using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;
using OhmKernel.Native;

using Xunit;

namespace OhmKernel.Tests.Session;

/// Space editing rules, palettes, ohm layers, patterns, finishes, look choices, tile
/// paints and shuffle match the Mac's Swift rules in the golden fixture, and apply end-to-end
/// through <see cref="EditSpaceLook"/>.
public sealed partial class SpaceColorTests {
    #region Actions - Tests

    /// Every palette applied to every house (195 looks): look fields, full paint including both
    /// light- and dark-window text tones, and `IsWorn` across every palette and house.
    [Fact]
    public void PalettesOnHousesMatchTheMac() {
        RuleTally looks = new("palette-on-house looks"), paint = new("palette-on-house paint"),
            worn = new("palette-on-house worn checks");
        var rows = Rows("paletteOnHouse");
        Assert.Equal(SpacePalette.All.Count * SpaceHouse.All.Count, rows.Count);
        StandaloneAnswers answers = new();
        foreach (var row in rows.Select(item => item!.AsArray())) {
            var palette = SpacePalette.All[row[0]!.GetValue<int>()];
            var house = SpaceHouse.All[row[1]!.GetValue<int>()];
            var applied = answers.Query(new EditedLook(house.Look, new PaletteEdit(palette)));
            var rendered = answers.Query(new LookPaint(applied));
            string where = $"{palette.Name} on {house.Name}";
            CompareEditFills(paint.Case(), Integers(row[2]!), rendered.Wells, $"{where} wells");
            CompareEditFills(paint, Integers(row[3]!), rendered.Slots, $"{where} slots");
            CompareEditFills(paint, Integers(row[4]!), rendered.OhmEntries, $"{where} ohm entries");
            paint.Near(Numbers(row[5]!), Channels(rendered.Primary), $"{where} primary");
            string tones = row[6]!.GetValue<string>();
            paint.Same(tones[0], ToneLetter(rendered.ToneOverPrimary), $"{where} over primary");
            paint.Same(tones[1], ToneLetter(rendered.ToneInLightWindow), $"{where} in light window");
            paint.Same(tones[2], ToneLetter(rendered.ToneInDarkWindow), $"{where} in dark window");
            looks.Case().Near(Number(row, 7), applied.TextureStrength, $"{where} texture");
            looks.Same(row[8]!.GetValue<string>(), applied.ThemeMode.Name, $"{where} theme");
            looks.Same(row[9]!.GetValue<string>(), applied.BannerPattern.Name, $"{where} pattern");
            string flags = row[10]!.GetValue<string>();
            looks.Same(flags[0], applied.HasCustomAppearance is { } custom ? Flag(custom) : '-', $"{where} custom");
            looks.Same(flags[1], Flag(applied.OhmFollowsSpace), $"{where} ohm follows Space");
            int[] expectedPalettes = Integers(row[11]!);
            int[] actualPalettes = [.. SpacePalette.All.Select((candidate, index) => (candidate, index))
                .Where(pair => pair.candidate.IsWorn(applied)).Select(pair => pair.index)];
            worn.Case().Same(string.Join(",", expectedPalettes), string.Join(",", actualPalettes), $"{where} worn palettes");
            int[] expectedHouses = Integers(row[12]!);
            int[] actualHouses = [.. SpaceHouse.All.Select((candidate, index) => (candidate, index))
                .Where(pair => pair.candidate.IsWorn(applied)).Select(pair => pair.index)];
            worn.Same(string.Join(",", expectedHouses), string.Join(",", actualHouses), $"{where} worn houses");
        }
        Report(looks, paint, worn);
    }

    /// Painting each of the six ohm layers across representative looks, including a plain-symbol
    /// icon (whose Emblem paints the Space's Accent).
    [Fact]
    public void PaintingOhmLayersMatchesTheMac() {
        RuleTally layers = new("painting ohm layers");
        var choices = SettingFills();
        foreach (var row in Rows("layerEdits").Select(item => item!.AsArray())) {
            var (name, look) = Looks.Value.Looks[row[0]!.GetValue<int>()];
            var layer = OhmLayer.All.Single(candidate => candidate.Slot == row[1]!.GetValue<int>());
            var edited = new StandaloneAnswers().Query(new EditedLook(look, new OhmLayerFillEdit(layer, choices[row[2]!.GetValue<int>()])));
            string where = $"{name}, {layer.Name} set to fill {row[2]}";
            layers.Case().Near(Numbers(row[3]!), [.. edited.Colors.Colors.SelectMany(Channels)], $"{where} colors");
            CompareGradients(layers, row[4], edited.ColorGradients, $"{where} gradients");
            layers.Same(row[5] is null, edited.Ohm.Palette is null, $"{where} ohm palette presence");
            if (row[5] is not null && edited.Ohm.Palette is not null)
                layers.Near(Numbers(row[5]!), [.. edited.Ohm.Palette.Colors.SelectMany(Channels)], $"{where} ohm palette");
            CompareGradients(layers, row[6], edited.Ohm.PaletteGradients, $"{where} ohm gradients");
            int[] actualIndices = [.. OhmLayer.All.Select(each => each.ColorIndex(edited.Ohm))];
            layers.Same(string.Join(",", Integers(row[7]!)), string.Join(",", actualIndices), $"{where} layer indices");
            string flags = row[8]!.GetValue<string>();
            layers.Same(flags[0], Flag(edited.SymbolColor is not null), $"{where} icon color");
            layers.Same(flags[1], Flag(edited.SymbolGradient is not null), $"{where} icon gradient");
            layers.Same(flags[2], edited.HasCustomAppearance is { } custom ? Flag(custom) : '-', $"{where} custom");
        }
        Report(layers);
    }

    /// Wearing every banner pattern from banner and gradient theme modes.
    [Fact]
    public void WearingBannerPatternsMatchesTheMac() {
        RuleTally patterns = new("wearing banner patterns");
        StandaloneAnswers answers = new();
        foreach (var row in Rows("patternEdits").Select(item => item!.AsArray())) {
            var (name, look) = Looks.Value.Looks[row[0]!.GetValue<int>()];
            var pattern = SpaceBannerPattern.Named(row[1]!.GetValue<string>())!;
            var edited = answers.Query(new EditedLook(look, new BannerPatternEdit(pattern)));
            string where = $"{name}, pattern {pattern.Name}";
            patterns.Case().Near(Numbers(row[2]!), [.. edited.Colors.Colors.SelectMany(Channels)], $"{where} colors");
            CompareGradients(patterns, row[3], edited.ColorGradients, $"{where} gradients");
            patterns.Same(row[4]!.GetValue<string>(), edited.ThemeMode.Name, $"{where} theme");
            patterns.Same(row[5]!.GetValue<string>(), edited.BannerPattern.Name, $"{where} pattern");
            string flags = row[6]!.GetValue<string>();
            patterns.Same(flags[0], edited.HasCustomAppearance is { } custom ? Flag(custom) : '-', $"{where} custom");
            patterns.Same(flags[1], Flag(edited.ShowsPattern), $"{where} shows pattern");
        }
        Report(patterns);
    }

    /// Applying each finish choice and detecting which finish choice a ohm wears.
    [Fact]
    public void OhmFinishChoicesMatchTheMac() {
        RuleTally finishes = new("ohm finish choices");
        StandaloneAnswers answers = new();
        foreach (var row in Rows("finishEdits").Select(item => item!.AsArray())) {
            var (name, look) = Looks.Value.Looks[row[0]!.GetValue<int>()];
            var choice = OhmFinishChoice.All[row[1]!.GetValue<int>()];
            var edited = answers.Query(new EditedLook(look, new OhmFinishEdit(choice)));
            string where = $"{name}, finish {choice.Name}";
            finishes.Case().Same(row[2]!.GetValue<string>(), edited.Ohm.Finish.Name, $"{where} finish");
            finishes.Same(row[3]!.GetValue<string>(), edited.Ohm.Depth.Name, $"{where} depth");
            finishes.Same(true, edited.HasCustomAppearance, $"{where} custom");
            string[] expectedWorn = [.. row[4]!.AsArray().Select(item => item!.GetValue<string>())];
            string[] actualWorn = [.. OhmFinishChoice.All.Where(candidate => candidate.IsWorn(edited.Ohm)).Select(candidate => candidate.Name)];
            finishes.Same(string.Join(",", expectedWorn), string.Join(",", actualWorn), $"{where} worn");
        }
        Report(finishes);
    }

    /// `LookChoices` for every golden look: worn house, palette and finish, starting look, ohm
    /// color mode, pattern flag, and every ohm layer's swatch, visibility, step and captions.
    [Fact]
    public void LookChoicesMatchTheMac() {
        RuleTally choices = new("look choices"), layers = new("look choice layers");
        var looks = Looks.Value.Looks;
        var rows = Rows("lookChoices");
        string[] strings = [.. Fixture["studioStrings"]!.AsArray().Select(item => item!.GetValue<string>())];
        Assert.Equal(looks.Count, rows.Count);
        StandaloneAnswers answers = new();
        for (int index = 0; index < rows.Count; index++) {
            var (name, look) = looks[index];
            var row = rows[index]!.AsArray();
            var actual = answers.Query(new LookChoices(look));
            choices.Case().Same(row[0]?.GetValue<string>(), actual.WornHouse?.Name, $"{name} worn house");
            choices.Same(row[1]?.GetValue<string>(), actual.WornPalette?.Name, $"{name} worn palette");
            choices.Same(row[2]?.GetValue<string>(), actual.WornFinish?.Name, $"{name} worn finish");
            choices.Same(row[3] is null, actual.StartingLook is null, $"{name} starting look presence");
            if (row[3] is { } expectedNode && actual.StartingLook is { } actualStart) {
                var expectedStart = expectedNode.AsArray();
                choices.Near(Numbers(expectedStart[0]!), [.. actualStart.Colors.Colors.SelectMany(Channels)], $"{name} starting colors");
                choices.Same(expectedStart[1]!.GetValue<string>(), actualStart.ThemeMode.Name, $"{name} starting theme");
                choices.Same(expectedStart[2]!.GetValue<string>(), actualStart.BannerPattern.Name, $"{name} starting pattern");
                choices.Same(expectedStart[3]!.GetValue<string>(), actualStart.IconStyle.Name, $"{name} starting icon");
                choices.Near(Number(expectedStart, 4), actualStart.TextureStrength, $"{name} starting texture");
                choices.Same(expectedStart[5]?.GetValue<string>(), actualStart.Ohm.StartingPresetId, $"{name} starting preset");
            }
            string flags = row[4]!.GetValue<string>();
            choices.Same(flags[0], Flag(actual.OhmFollowsSpace), $"{name} ohm follows Space");
            choices.Same(flags[1], Flag(actual.ShowsPattern), $"{name} shows pattern");
            var expectedLayers = row[5]!.AsArray();
            layers.Case().Same(expectedLayers.Count, actual.OhmLayers.Count, $"{name} layer count");
            for (int slot = 0; slot < Math.Min(expectedLayers.Count, actual.OhmLayers.Count); slot++) {
                var golden = expectedLayers[slot]!.AsArray();
                var layer = actual.OhmLayers[slot];
                string where = $"{name} layer {slot}";
                layers.Same(OhmLayer.All[slot], layer.Layer, $"{where} identity");
                CompareEditFills(layers, [golden[0]!.GetValue<int>()], [layer.Fill], $"{where} fill");
                layers.Same(golden[1]!.GetValue<int>() == 1, layer.IsDrawn, $"{where} isDrawn");
                layers.Same(OhmStudioStep.All[golden[2]!.GetValue<int>()], layer.EnablingStep, $"{where} step");
                layers.Same(strings[golden[3]!.GetValue<int>()], layer.Title.Text, $"{where} title");
                layers.Same(strings[golden[4]!.GetValue<int>()], layer.EnablingHint.Text, $"{where} hint");
            }
        }
        Report(choices, layers);
    }

    /// `LookTiles` answers every house tile's paint and every palette tile's drawn fills, cached
    /// across calls.
    [Fact]
    public void LookTilesMatchesHousesAndPalettes() {
        StandaloneAnswers answers = new();
        var first = answers.Query(new LookTiles());
        var second = answers.Query(new LookTiles());
        Assert.Same(first, second);
        Assert.Equal(SpaceHouse.All.Count, first.Houses.Count);
        foreach (var (house, tile) in SpaceHouse.All.Zip(first.Houses)) {
            Assert.Equal(house, tile.House);
            Assert.Equal(EncodedPaint(house.Look.Paint()), EncodedPaint(tile.Paint));
        }
        Assert.Equal(SpacePalette.All.Count, first.Palettes.Count);
        foreach (var (palette, tile) in SpacePalette.All.Zip(first.Palettes)) {
            Assert.Equal(palette, tile.Palette);
            Assert.Equal(palette.BackgroundFill.Drawn().Picked, tile.Background.Picked);
            Assert.Equal(palette.BackgroundFill.Drawn().Middle, tile.Background.Middle);
            Assert.Equal(palette.AccentFill.Drawn().Picked, tile.Accent.Picked);
            Assert.Equal(palette.AccentFill.Drawn().Middle, tile.Accent.Middle);
        }
    }

    /// Every `SpaceLookEdit` applied through `EditSpaceLook` produces the same normalized look as
    /// `EditedLook` and publishes `SpaceSettingsChanged` with that look and its paint.
    [Fact]
    public void EditSpaceLookAppliesEveryEditAndPublishesPaint() {
        using var app = new OhmApp();
        var workspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
        var space = app.Workspace(workspace).Current.Spaces[0].Id;
        app.Send(new SetSpaceBranding(workspace, space, SpaceHouse.Lion.Look));
        StandaloneAnswers answers = new();

        SpaceLookEdit[] edits = [
            new WellFillEdit(SpaceWell.Background, new([new(0.15, 0.3, 0.6), new(0.25, 0.5, 0.7)], SpaceGradientKind.Linear, 45)),
            new OhmLayerFillEdit(OhmLayer.Field, new([new(0.85, 0.4, 0.2)], SpaceGradientKind.Linear, 90)),
            new FollowSpaceColorsEdit(),
            new BannerPatternEdit(SpaceBannerPattern.Chevron),
            new OhmFinishEdit(OhmFinishChoice.Embossed),
            new PaletteEdit(SpacePalette.Sunset),
            new ShuffleEdit(Seed: 42)
        ];

        foreach (var edit in edits) {
            var before = app.Workspace(workspace).Current.Spaces[0].Settings.Look;
            var expected = answers.Query(new EditedLook(before, edit));
            var published = Assert.Single(app.Send(new EditSpaceLook(workspace, space, edit)).OfType<SpaceSettingsChanged>());
            Assert.Equal(expected, published.Settings.Branding);
            Assert.Equal(EncodedPaint(expected.Paint()), EncodedPaint(published.Settings.Paint));
        }
    }

    /// `EditSpaceLook` refuses a borrowed workspace and a locked Space, matching `SetSpaceBranding`.
    [Fact]
    public void EditSpaceLookRefusesUnownedOrLockedSpace() {
        using var app = new OhmApp();
        var seed = new StandaloneAnswers().Query(new FirstInstallSession());
        var workspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Persistent, seed)));
        var space = app.Workspace(workspace).Current.Spaces[0];
        var borrowed = TestWorkspaces.Opened(app.Send(new BorrowSpace(workspace, space.Id, space.ProfileId)));

        Assert.Equal(new BorrowedProfileRequiresOwner(borrowed), Assert.Throws<Rejected>(() =>
            app.Send(new EditSpaceLook(borrowed, space.Id, new PaletteEdit(SpacePalette.Ocean)))).Rejection);

        app.Send(new SetSpaceAccess(workspace, space.Id, SpaceAccessPolicy.DeviceOwnerAuthentication));
        app.Send(new LockSpace(space.Id));

        Assert.Equal(new SpaceLocked(space.Id), Assert.Throws<Rejected>(() =>
            app.Send(new EditSpaceLook(workspace, space.Id, new PaletteEdit(SpacePalette.Ocean)))).Rejection);
    }

    /// Shuffling across 1,000 seeds and every house always yields offered parts, in-bounds layer
    /// indices, a self-normalized branding, and deterministic output for each seed.
    [Fact]
    public void ShuffleProducesValidNormalizedOhmsAcrossSeedsAndHouses() {
        StandaloneAnswers answers = new();
        foreach (var house in SpaceHouse.All) {
            for (int seed = 0; seed < 1_000; seed++) {
                var edit = new ShuffleEdit(seed);
                var shuffled = answers.Query(new EditedLook(house.Look, edit));
                Assert.Equal(SpaceIconStyle.LayeredOhm, shuffled.IconStyle);
                Assert.Contains(shuffled.Ohm.Backplate, OhmBackplate.Offered);
                Assert.Contains(shuffled.Ohm.FieldDivision, OhmFieldDivision.Offered);
                Assert.Contains(shuffled.Ohm.Ordinary, OhmOrdinary.Offered);
                Assert.True(shuffled.Ohm.Symbol.IsOffered);
                Assert.Contains(shuffled.Ohm.Trim, OhmTrim.Offered);
                Assert.Contains(shuffled.Ohm.ChargeLayout, OhmChargeLayout.Offered);
                Assert.Null(shuffled.Ohm.Charge);
                Assert.True(shuffled.OhmFollowsSpace);
                Assert.True(shuffled.HasCustomAppearance);
                int count = shuffled.Ohm.LayerColorCount(shuffled.Colors);
                foreach (var layer in OhmLayer.All) {
                    int index = layer.ColorIndex(shuffled.Ohm);
                    Assert.InRange(index, 0, count - 1);
                }
                Assert.Equal(shuffled, SpaceBranding.Normalized(shuffled));
            }
            Assert.Equal(answers.Query(new EditedLook(house.Look, new ShuffleEdit(777))),
                answers.Query(new EditedLook(house.Look, new ShuffleEdit(777))));
        }
    }

    /// Ohm Studio's galleries offer the Mac's parts in its order (`BrowserOhmForgeChoices.swift`), each
    /// followed by a part the ohm wears that is none of them, and a sidebar drawn as one gradient wears Solid.
    [Fact]
    public void LookChoicesOfferTheMacsPartsInItsOrder() {
        Assert.Equal(["shield", "frenchShield", "circle", "seal", "hexagon", "octagon", "diamond", "banner"],
            OhmBackplate.Offered.Select(part => part.Name));
        Assert.Equal(["plain", "perPale", "perFess", "perBend", "perChevron", "quarterly", "barry"],
            OhmFieldDivision.Offered.Select(part => part.Name));
        Assert.Equal(["none", "pale", "fess", "bend", "chevron", "cross", "saltire", "chief"],
            OhmOrdinary.Offered.Select(part => part.Name));
        Assert.Equal(["none", "line", "doubleLine", "laurel", "sunburst", "doubleRing", "beaded"],
            OhmTrim.Offered.Select(part => part.Name));
        Assert.Equal(["single", "paired", "trio"], OhmChargeLayout.Offered.Select(part => part.Name));

        StandaloneAnswers answers = new();
        var look = SpaceHouse.Lion.Look;
        var offered = answers.Query(new LookChoices(look with {
            Ohm = look.Ohm with {
                Backplate = OhmBackplate.Seal,
                FieldDivision = OhmFieldDivision.Barry,
                Ordinary = OhmOrdinary.Chief,
                Trim = OhmTrim.Laurel,
                ChargeLayout = OhmChargeLayout.Trio
            }
        }));
        Assert.Equal(OhmBackplate.Offered, offered.Shapes);
        Assert.Equal(OhmFieldDivision.Offered, offered.Fields);
        Assert.Equal(OhmOrdinary.Offered, offered.Bands);
        Assert.Equal(OhmTrim.Offered, offered.Borders);
        Assert.Equal(OhmChargeLayout.Offered, offered.Arrangements);

        var kept = answers.Query(new LookChoices(look with {
            Ohm = look.Ohm with {
                Backplate = OhmBackplate.RoundedSquare,
                FieldDivision = OhmFieldDivision.Checky,
                Ordinary = OhmOrdinary.Pall,
                Trim = OhmTrim.Seal,
                ChargeLayout = OhmChargeLayout.Ring
            }
        }));
        Assert.Equal([.. OhmBackplate.Offered, OhmBackplate.RoundedSquare], kept.Shapes);
        Assert.Equal([.. OhmFieldDivision.Offered, OhmFieldDivision.Checky], kept.Fields);
        Assert.Equal([.. OhmOrdinary.Offered, OhmOrdinary.Pall], kept.Bands);
        Assert.Equal([.. OhmTrim.Offered, OhmTrim.Seal], kept.Borders);
        Assert.Equal([.. OhmChargeLayout.Offered, OhmChargeLayout.Ring], kept.Arrangements);

        var patterned = look with { ThemeMode = SpaceThemeMode.Banner, BannerPattern = SpaceBannerPattern.Chevron };
        Assert.Equal(SpaceBannerPattern.Chevron, answers.Query(new LookChoices(patterned)).WornPattern);
        Assert.Equal(SpaceBannerPattern.Solid,
            answers.Query(new LookChoices(patterned with { ThemeMode = SpaceThemeMode.Gradient })).WornPattern);
    }

    #endregion

    #region Actions - Comparing

    private static List<ColorFill> SettingFills() => [.. Fixture["recipe"]!["looks"]!["settings"]!["fills"]!.AsArray().Select(choice =>
        new ColorFill([.. choice!["colors"]!.AsArray().Select(color => Color(color!))],
            SpaceGradientKind.Named(choice["kind"]?.GetValue<string>()) ?? SpaceGradientKind.Linear, choice["angle"]!.GetValue<double>()))];

    private static void CompareEditFills(RuleTally tally, int[] expected, IReadOnlyList<DrawnFill> actual, string where) {
        var fills = Rows("editFills");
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

    private static byte[] EncodedPaint(SpacePaint paint) => Encoded(writer => ContractCodec.WriteSpacePaint(writer, paint));

    #endregion
}
