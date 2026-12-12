using System.Text.Json.Nodes;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

internal sealed partial record SpacePayload {
    #region Static Variables

    /// Branding stored before rendering versions were recorded is version one.
    private const int FirstRenderingVersion = 1;

    #endregion

    #region Actions - Branding

    /// A branding as every client reads it: its colors, strength and ohm
    /// are required, a term a client cannot name takes its default, and every
    /// value is kept within the range the renderer draws. It keeps the
    /// rendering version it was written with, so the core's rules put a
    /// branding from before the baseline vocabulary in today's units once, and
    /// leave one already in them as it is.
    private static SpaceBranding ReadBranding(SyncPayloadReader value) {
        bool keepsReadable = value.OptionalFlag(StoredSessionCodec.Key.KeepsControlsReadable) ?? true;
        double fade = value.OptionalNumber(StoredSessionCodec.Key.ReadabilityFade) ?? (keepsReadable ? SpaceBranding.LegacyReadabilityFade : 0);
        int version = Whole(value.OptionalInteger(StoredSessionCodec.Key.RenderingVersion) ?? FirstRenderingVersion);
        var colors = value.Array(StoredSessionCodec.Key.Colors).Select(Color).ToArray();
        var branding = new SpaceBranding(new(colors),
            SpaceBannerPattern.Named(value.TolerantText(StoredSessionCodec.Key.BannerPattern)) ?? SpaceBannerPattern.Solid,
            value.Number(StoredSessionCodec.Key.BannerStrength), fade, fade > 0,
            SpaceThemeMode.Named(value.TolerantText(StoredSessionCodec.Key.ThemeMode)) ?? SpaceThemeMode.Banner,
            value.OptionalNumber(StoredSessionCodec.Key.GradientAngle) ?? 0,
            StoredSessionCodec.Texture(value.OptionalFlag(StoredSessionCodec.Key.ShowsTexture), value.TolerantNumber(StoredSessionCodec.Key.TextureStrength)),
            SpaceIconStyle.Named(value.TolerantText(StoredSessionCodec.Key.IconStyle)) ?? SpaceIconStyle.SimpleSymbol,
            value.Value[StoredSessionCodec.Key.SymbolColor] is { } symbolColor ? Color(symbolColor) : null,
            ReadOhm(value.Nested(StoredSessionCodec.Key.Ohm)), version, value.TolerantNumber(StoredSessionCodec.Key.FolderColorIntensity) ?? 0,
            SpaceTextColorMode.Named(value.TolerantText(StoredSessionCodec.Key.TextColorMode)) ?? SpaceTextColorMode.Automatic,
            value.OptionalFlag(StoredSessionCodec.Key.HasCustomAppearance),
            SpaceGradientKind.Named(value.TolerantText(StoredSessionCodec.Key.GradientKind)),
            Gradient(value.Value[StoredSessionCodec.Key.SymbolGradient]), Gradients(value.Value[StoredSessionCodec.Key.ColorGradients]));
        return SpaceBranding.Normalized(branding);
    }

    /// A ohm as every client reads it: each member it cannot read takes its
    /// neutral value, a figure it cannot read is none, and a palette color's
    /// gradient it cannot read is plain.
    private static SpaceOhm ReadOhm(SyncPayloadReader value) {
        int Index(string key, int fallback = 0) => Whole(value.TolerantInteger(key) ?? fallback);
        double Measure(OhmMeasure measure) => value.TolerantNumber(measure.Name) ?? measure.Default;
        int Count(OhmMeasure measure) => Whole(value.TolerantInteger(measure.Name) ?? (int)measure.Default);
        return new(OhmBackplate.Named(value.TolerantText(StoredSessionCodec.Key.Backplate)) ?? OhmBackplate.Shield,
            OhmFieldDivision.Named(value.TolerantText(StoredSessionCodec.Key.FieldDivision)) ?? OhmFieldDivision.Plain,
            OhmOrdinary.Named(value.TolerantText(StoredSessionCodec.Key.Ordinary)) ?? OhmOrdinary.None,
            OhmTrim.Named(value.TolerantText(StoredSessionCodec.Key.Trim)) ?? OhmTrim.None,
            OhmSymbol.Named(value.TolerantText(StoredSessionCodec.Key.Symbol)) ?? OhmSymbol.Fallback,
            OhmChargeLayout.Named(value.TolerantText(StoredSessionCodec.Key.ChargeLayout)) ?? OhmChargeLayout.Single,
            Index(StoredSessionCodec.Key.BackplateColorIndex), Index(StoredSessionCodec.Key.SecondaryFieldColorIndex), Index(StoredSessionCodec.Key.OrdinaryColorIndex), Index(StoredSessionCodec.Key.TrimColorIndex),
            Index(StoredSessionCodec.Key.SymbolColorIndex), value.TolerantText(StoredSessionCodec.Key.StartingPresetId), Index(StoredSessionCodec.Key.EdgeColorIndex, Index(StoredSessionCodec.Key.TrimColorIndex)),
            Palette(value.Value[StoredSessionCodec.Key.Palette]), Charge(value.Value[StoredSessionCodec.Key.Charge]),
            Measure(OhmMeasure.PlateScale), Measure(OhmMeasure.EdgeWidth), Count(OhmMeasure.DivisionCount),
            OhmFinish.Named(value.TolerantText(StoredSessionCodec.Key.Finish)) ?? OhmFinish.Flat,
            Measure(OhmMeasure.OrdinaryWidth), Measure(OhmMeasure.TrimWeight), Count(OhmMeasure.TrimDetail),
            Measure(OhmMeasure.ChargeScale), Measure(OhmMeasure.ChargeOffset),
            OhmChargeWeight.Named(value.TolerantText(StoredSessionCodec.Key.ChargeWeight)) ?? OhmChargeWeight.Bold,
            Measure(OhmMeasure.SheenAngle), Count(OhmMeasure.SealTeeth), value.TolerantFlag(StoredSessionCodec.Key.ShowsOutline) ?? false,
            OhmDepth.Named(value.TolerantText(StoredSessionCodec.Key.Depth)) ?? OhmDepth.None, Gradients(value.Value[StoredSessionCodec.Key.PaletteGradients]));
    }

    /// A ohm's own palette, or null when it has none every client reads.
    private static ColorPalette? Palette(JsonNode? node) {
        if (node is null) return null;
        try {
            return new([.. (node as JsonArray ?? throw new UnreadableSyncPayloadException()).Select(Color)]);
        } catch (UnreadableSyncPayloadException) {
            return null;
        }
    }

    /// The gradient a color runs on into, or null when it has none every client
    /// reads: colors no client reads leave it plain, a kind no client knows
    /// runs along a line, and the angle is none unless it says.
    private static BrandGradient? Gradient(JsonNode? node) {
        if (node is not JsonObject) return null;
        var value = new SyncPayloadReader(node, SyncPayloadForm.Journal);
        return new(Palette(value.Value[StoredSessionCodec.Key.Colors]) ?? new([]), SpaceGradientKind.Named(value.TolerantText(StoredSessionCodec.Key.Kind)),
            value.TolerantNumber(StoredSessionCodec.Key.Angle) ?? 0);
    }

    /// The gradients a palette's colors run on into, by index, or null when it
    /// has none every client reads. A slot no client reads is plain.
    private static PaletteGradients? Gradients(JsonNode? node) =>
        node is JsonArray slots ? new([.. slots.Select(slot => Gradient(slot) ?? BrandGradient.Plain)]) : null;

    /// A ohm's custom figure, or null when it has none every client reads. A
    /// kind no client knows draws nothing; a heraldic figure no client knows is
    /// the mountain; a monogram is serif unless it says.
    private static OhmCharge? Charge(JsonNode? node) {
        if (node is not JsonObject) return null;
        try {
            var value = new SyncPayloadReader(node, SyncPayloadForm.Journal);
            string text = value.OptionalText(StoredSessionCodec.Key.Value) ?? "";
            var kind = OhmChargeKind.Named(value.TolerantText(StoredSessionCodec.Key.Kind)) ?? OhmChargeKind.None;
            return kind.Read(text, value.TolerantText(StoredSessionCodec.Key.Style));
        } catch (UnreadableSyncPayloadException) {
            return null;
        }
    }

    /// A color a record spells by component, or by the name of a tincture as
    /// builds before stored colors whole did, each component kept
    /// within 0 through 1 and alpha opaque unless it says.
    internal static BrandColor Color(JsonNode? node) {
        if (node is JsonValue named && named.GetValueKind() == System.Text.Json.JsonValueKind.String
            && Tincture.Named(named.GetValue<string>()) is { } tincture) return tincture.Color;
        var value = new SyncPayloadReader(node, SyncPayloadForm.Journal);
        return new(Unit(value.Number(StoredSessionCodec.Key.Red)), Unit(value.Number(StoredSessionCodec.Key.Green)), Unit(value.Number(StoredSessionCodec.Key.Blue)),
            Unit(value.OptionalNumber(StoredSessionCodec.Key.Alpha) ?? 1));
    }

    /// A branding as every client writes it.
    private static JsonObject EncodeBranding(SpaceBranding branding) => StoredSessionCodec.Encode(branding);

    private static double Unit(double value) => Math.Clamp(value, 0, 1);

    /// A whole number a client holds in a 64-bit integer, within the range an
    /// index or a count here holds: anything outside it is out of every range.
    private static int Whole(long value) => (int)Math.Clamp(value, int.MinValue, int.MaxValue);

    #endregion
}
