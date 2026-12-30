using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests.Session;

public sealed class SpaceIconChoiceTests {
    [Fact]
    public void ATemplateReplacesTheColorsAndTheIconTogether() {
        var own = OwnLook();
        var house = SpaceHouse.Winter;

        var started = house.Applying(own);

        Assert.Equal(house.Look.Colors, started.Colors);
        Assert.Equal(house.Look.ColorGradients, started.ColorGradients);
        Assert.Null(started.SymbolColor);
        Assert.Equal(SpaceIconStyle.LayeredOhm, started.IconStyle);
        Assert.Equal(house.Name, started.Ohm.StartingPresetId);
        Assert.False(started.HasCustomAppearance);
    }

    /// A look the person made before the wells: three colors set by hex
    /// running as one gradient down the sidebar, under a plain symbol in a
    /// color of its own.
    private static SpaceBranding OwnLook() => SpaceBranding.Normalized(SpaceBranding.Legacy(SpaceAccent.Teal, "leaf.fill") with {
        Colors = new([Hex(0x1D2340), Hex(0x5B2A86), Hex(0xF6C85F)]),
        ThemeMode = SpaceThemeMode.Gradient,
        GradientAngle = 120,
        SymbolColor = Hex(0xF6C85F),
        ColorGradients = new([BrandGradient.Plain, new(new([Hex(0xE07A5F)]), Kind: null, Angle: 90)]),
        TextureStrength = 0.3,
        HasCustomAppearance = true
    });

    private static BrandColor Hex(int rgb) => new((rgb >> 16 & 0xFF) / 255.0, (rgb >> 8 & 0xFF) / 255.0, (rgb & 0xFF) / 255.0);
}
