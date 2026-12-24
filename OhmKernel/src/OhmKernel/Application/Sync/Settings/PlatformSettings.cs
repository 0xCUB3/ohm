using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The settings the platform keeps itself, as it said them last.
internal sealed class PlatformSettings() : SettingsArea("platform/") {
    #region Variables

    private volatile IReadOnlyDictionary<PlatformSetting, PlatformSettingValue>? values;

    /// Not before the platform said what it has.
    public override bool IsReady => values is not null;

    #endregion

    #region Actions - Settings

    /// Notes what the platform keeps.
    public void Keep(IReadOnlyList<PlatformSettingValue> kept) => values = kept.DistinctBy(value => value.Setting).ToDictionary(value => value.Setting);

    public override void Read(Dictionary<string, JsonObject> values, HashSet<string> withheld, Func<string, bool> isKept) {
        foreach (var (setting, value) in this.values!)
            if ((value.Flag is { } flag ? JsonValue.Create(flag) : JsonValue.Create(value.Text)) is { } set) values[Prefix + setting.Name] = One(set);
    }

    public override IReadOnlyList<Change> Take(IReadOnlyDictionary<string, JsonObject?> changed) {
        var arrived = changed.Select(entry => (Setting: PlatformSetting.Named(entry.Key[Prefix.Length..]), Value: entry.Value?[Is]))
            .Where(entry => entry.Setting is not null).Select(entry => entry.Value?.GetValueKind() is JsonValueKind.True or JsonValueKind.False
                ? new PlatformSettingValue(entry.Setting!, entry.Value.GetValue<bool>(), null)
                : new(entry.Setting!, null, entry.Value?.GetValue<string>())).ToList();
        Keep([.. arrived, .. values!.Values]);
        return arrived.Count == 0 ? [] : [new PlatformSettingsArrived(arrived)];
    }

    #endregion
}
