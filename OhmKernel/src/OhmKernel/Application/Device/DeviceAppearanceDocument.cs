using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// This device's appearance as the device store keeps it: one JSON document
/// that names every choice by the name its set gives it, and every number,
/// switch and color by its own name. A value this build cannot read keeps its
/// standard, a number is held to its range, and a document that does not read
/// at all reads as the appearance a device starts with. Writing keeps the
/// members a later build added, so this build never takes them away.
internal static class DeviceAppearanceDocument {
    #region Static Variables

    private const string ModeKey = "mode";
    private const string SurfaceMaterialKey = "surfaceMaterial";
    private const string SurfaceToneKey = "surfaceTone";
    private const string AddressBarPlacementKey = "addressBarPlacement";
    private const string SidebarSpacingKey = "sidebarSpacing";
    private const string PinLayoutKey = "pinLayout";
    private const string SpaceIconsKey = "spaceIcons";
    private const string SpaceIconSizingKey = "spaceIconSizing";
    private const string TabBordersKey = "tabBorders";
    private const string SelectedTabStyleKey = "selectedTabStyle";
    private const string TabStatusStyleKey = "tabStatusStyle";
    private const string AddressDisplayKey = "addressDisplay";
    private const string NumbersKey = "numbers";
    private const string SwitchesKey = "switches";
    private const string ColorsKey = "colors";
    private const string RedKey = "red";
    private const string GreenKey = "green";
    private const string BlueKey = "blue";
    private const string AlphaKey = "alpha";

    #endregion

    #region Actions - Reading

    /// The appearance `document` holds, or the one a device starts with when
    /// there is none or it does not read.
    public static DeviceAppearance Read(string? document) {
        if (document is null || Parse(document) is not { } value) return DeviceAppearance.Default;
        var standard = DeviceAppearance.Default;
        var appearance = standard with {
            Mode = AppearanceMode.Named(Text(value[ModeKey])) ?? standard.Mode,
            SurfaceMaterial = SurfaceMaterial.Named(Text(value[SurfaceMaterialKey])) ?? standard.SurfaceMaterial,
            SurfaceTone = SurfaceTone.Named(Text(value[SurfaceToneKey])) ?? standard.SurfaceTone,
            AddressBarPlacement = AddressBarPlacement.Named(Text(value[AddressBarPlacementKey])) ?? standard.AddressBarPlacement,
            SidebarSpacing = SidebarSpacing.Named(Text(value[SidebarSpacingKey])) ?? standard.SidebarSpacing,
            PinLayout = PinLayout.Named(Text(value[PinLayoutKey])) ?? standard.PinLayout,
            SpaceIcons = SpaceIconDisplay.Named(Text(value[SpaceIconsKey])),
            SpaceIconSizing = SpaceIconSizing.Named(Text(value[SpaceIconSizingKey])) ?? standard.SpaceIconSizing,
            Tabs = standard.Tabs with {
                Borders = TabBorderScope.Named(Text(value[TabBordersKey])) ?? standard.Tabs.Borders,
                SelectedTabStyle = SelectedTabStyle.Named(Text(value[SelectedTabStyleKey])) ?? standard.Tabs.SelectedTabStyle,
                StatusStyle = TabStatusStyle.Named(Text(value[TabStatusStyleKey])) ?? standard.Tabs.StatusStyle
            },
            Address = standard.Address with {
                Display = AddressDisplay.Named(Text(value[AddressDisplayKey])) ?? standard.Address.Display
            }
        };
        var numbers = value[NumbersKey] as JsonObject ?? [];
        appearance = AppearanceNumber.All.Aggregate(appearance, (current, number) =>
            Number(numbers[number.Name]) is { } stored ? number.Setting(current, stored) : current);
        var switches = value[SwitchesKey] as JsonObject ?? [];
        appearance = AppearanceSwitch.All.Aggregate(appearance, (current, choice) =>
            switches[choice.Name] is JsonValue flag && flag.TryGetValue<bool>(out bool on) ? choice.Setting(current, on) : current);
        var colors = value[ColorsKey] as JsonObject ?? [];
        return AppearanceColor.All.Aggregate(appearance, (current, color) =>
            colors[color.Name] is JsonObject stored ? color.Setting(current, Color(stored)) : current);
    }

    private static JsonObject? Parse(string document) {
        try {
            return JsonNode.Parse(document, documentOptions: JsonDepth.Preferences.Options) as JsonObject;
        } catch (JsonException) {
            return null;
        }
    }

    private static BrandColor? Color(JsonObject value) =>
        Number(value[RedKey]) is { } red && Number(value[GreenKey]) is { } green && Number(value[BlueKey]) is { } blue
            ? new BrandColor(red, green, blue, Number(value[AlphaKey]) ?? 1)
            : null;

    #endregion

    #region Actions - Writing

    /// `appearance` as its one document, over `kept`, the document the store
    /// holds now, whose members this build does not know stay as they are.
    public static string Write(DeviceAppearance appearance, string? kept) {
        ArgumentNullException.ThrowIfNull(appearance);
        var document = kept is null ? [] : Parse(kept) ?? [];
        document[ModeKey] = appearance.Mode.Name;
        document[SurfaceMaterialKey] = appearance.SurfaceMaterial.Name;
        document[SurfaceToneKey] = appearance.SurfaceTone.Name;
        document[AddressBarPlacementKey] = appearance.AddressBarPlacement.Name;
        document[SidebarSpacingKey] = appearance.SidebarSpacing.Name;
        document[PinLayoutKey] = appearance.PinLayout.Name;
        document[SpaceIconSizingKey] = appearance.SpaceIconSizing.Name;
        document[TabBordersKey] = appearance.Tabs.Borders.Name;
        document[SelectedTabStyleKey] = appearance.Tabs.SelectedTabStyle.Name;
        document[TabStatusStyleKey] = appearance.Tabs.StatusStyle.Name;
        document[AddressDisplayKey] = appearance.Address.Display.Name;
        if (appearance.SpaceIcons is { } icons) document[SpaceIconsKey] = icons.Name;
        else document.Remove(SpaceIconsKey);
        var numbers = Member(document, NumbersKey);
        foreach (var number in AppearanceNumber.All) numbers[number.Name] = number.Value(appearance);
        var switches = Member(document, SwitchesKey);
        foreach (var choice in AppearanceSwitch.All) switches[choice.Name] = choice.IsOn(appearance);
        var colors = Member(document, ColorsKey);
        foreach (var color in AppearanceColor.All) {
            if (color.Value(appearance) is { } value)
                colors[color.Name] = new JsonObject {
                    [RedKey] = value.Red,
                    [GreenKey] = value.Green,
                    [BlueKey] = value.Blue,
                    [AlphaKey] = value.Alpha
                };
            else colors.Remove(color.Name);
        }
        return document.ToJsonString();
    }

    /// The object `document` keeps under `key`, made when it keeps none.
    private static JsonObject Member(JsonObject document, string key) {
        if (document[key] is JsonObject member) return member;
        var made = new JsonObject();
        document[key] = made;
        return made;
    }

    #endregion

    #region Actions - Support

    private static string? Text(JsonNode? node) => node is JsonValue value && value.TryGetValue<string>(out var text) ? text : null;

    private static double? Number(JsonNode? node) =>
        node is JsonValue value && value.TryGetValue<double>(out var number) ? number : null;

    #endregion
}
