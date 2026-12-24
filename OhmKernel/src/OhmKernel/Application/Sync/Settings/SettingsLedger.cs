using System.Collections.Immutable;
using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

/// One setting as this device keeps it to sync: `Entry`, what every device
/// comes to hold; `Shown`, how this device said it last, which only a change
/// the person makes differs from; whether this device took the entry on yet;
/// `Arriving`, another device's copy that waits for a piece of its text; and
/// `Sent`, the version iCloud holds.
internal sealed record KeptSetting(SettingEntry? Entry, JsonObject? Shown, bool IsApplied, SettingEntry? Arriving, SyncVersion? Sent) {
    #region Static Variables

    private const string EntryKey = "entry";
    private const string VersionKey = "version";
    private const string ShownKey = "shown";
    private const string AppliedKey = "applied";
    private const string ArrivingKey = "arriving";
    private const string ArrivingVersionKey = "arrivingVersion";
    private const string SentKey = "sent";

    #endregion

    #region Actions - Coding

    public string Encoded() => new JsonObject {
        [EntryKey] = Entry?.Encoded(),
        [VersionKey] = Entry is null ? null : SettingEntry.Encoded(Entry.Version),
        [ShownKey] = Shown?.DeepClone(),
        [AppliedKey] = IsApplied,
        [ArrivingKey] = Arriving?.Encoded(),
        [ArrivingVersionKey] = Arriving is null ? null : SettingEntry.Encoded(Arriving.Version),
        [SentKey] = Sent is null ? null : SettingEntry.Encoded(Sent)
    }.ToJsonString();

    /// The setting `document` keeps, or null when it does not read.
    public static KeptSetting? Decoded(string document) {
        try {
            var value = JsonNode.Parse(document)!.AsObject();
            SettingEntry? Entry(string body, string version) =>
                value[body] is { } entry && value[version] is { } written ? SettingEntry.Decoded(entry, SettingEntry.DecodedVersion(written)) : null;
            var kept = new KeptSetting(Entry(EntryKey, VersionKey), value[ShownKey]?.DeepClone().AsObject(), value[AppliedKey]!.GetValue<bool>(),
                Entry(ArrivingKey, ArrivingVersionKey), value[SentKey] is { } sent ? SettingEntry.DecodedVersion(sent) : null);
            return kept.Entry is null && kept.Arriving is null ? null : kept;
        } catch (Exception error) when (error is JsonException or InvalidOperationException or FormatException or NullReferenceException) {
            return null;
        }
    }

    #endregion
}

#endregion

/// Every setting this device keeps to sync, by the identity it travels as, and
/// the pieces of text iCloud holds, and the areas that said what they have. The
/// device store keeps it beside the settings themselves, so what changed on
/// each side stays told apart.
internal sealed record SettingsLedger(ImmutableDictionary<Guid, KeptSetting> Settings, ImmutableHashSet<Guid> SentPieces,
    ImmutableHashSet<string> Begun) {
    #region Static Variables

    public static SettingsLedger Empty { get; } = new(ImmutableDictionary<Guid, KeptSetting>.Empty, [], []);

    #endregion

    #region Variables

    /// The pieces of text the settings this device holds name.
    public ImmutableHashSet<Guid> Pieces => [.. Settings.Values.SelectMany(kept => kept.Entry?.Pieces ?? [])];

    /// The pieces of text the copies that wait name.
    public ImmutableHashSet<Guid> ArrivingPieces => [.. Settings.Values.SelectMany(kept => kept.Arriving?.Pieces ?? [])];

    /// The latest clock any version here has.
    public ulong Clock => Settings.Values.SelectMany(kept => new[] { kept.Entry, kept.Arriving }).OfType<SettingEntry>()
        .Select(entry => entry.Version.Clock).DefaultIfEmpty().Max();

    #endregion

    #region Actions - Settings

    public KeptSetting? this[Guid id] => Settings.GetValueOrDefault(id);

    /// The ledger as if iCloud held none of it.
    public SettingsLedger Unsent() => new(Settings.ToImmutableDictionary(entry => entry.Key, entry => entry.Value with { Sent = null }), [], Begun);

    public SettingsLedger With(Guid id, KeptSetting kept) => this with { Settings = Settings.SetItem(id, kept) };

    #endregion
}
