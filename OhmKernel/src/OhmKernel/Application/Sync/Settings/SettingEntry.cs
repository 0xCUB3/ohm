using System.Collections.Immutable;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// One thing the person set, as every device that syncs holds it: its name,
/// what they set, or null once it is as it starts again, the version that
/// wrote it, which version last changed each member, and which versions of it
/// that one had seen, by the device that wrote them.
///
/// A change replaces only what it had seen; when two had not seen each other,
/// keeping wins over removing, a text keeps the lines of both, and anything
/// else is the later one's.
internal sealed record SettingEntry(string Name, JsonObject? Value, SyncVersion Version,
    ImmutableSortedDictionary<string, SyncVersion> Changed, ImmutableSortedDictionary<Guid, ulong> Seen) {
    #region Static Variables

    /// The member that holds a text, as the pieces it is made of.
    public const string Text = "text";

    private const string NameKey = "name";
    private const string ValueKey = "value";
    private const string ChangedKey = "changed";
    private const string SeenKey = "seen";

    private static readonly SyncVersion Never = new(0, Guid.Empty);

    #endregion

    #region Variables

    /// What the entry travels as.
    public Guid Id { get; } = IdOf(Name);

    /// The kind of record it travels as, which says which part of sync it is of.
    public SyncRecordKind Kind => Name.StartsWith(AdBlockerSettings.Area, StringComparison.Ordinal) ? SyncRecordKind.AdBlockerSetting : SyncRecordKind.Setting;

    /// The pieces of text it names.
    public IEnumerable<Guid> Pieces => Value?[Text] is JsonArray pieces ? pieces.Select(piece => Guid.Parse(piece!.GetValue<string>())) : [];

    #endregion

    #region Actions - Naming

    /// How the setting `name` names is named on the wire: the same on every device.
    public static Guid IdOf(string name) => new(SHA256.HashData(Encoding.UTF8.GetBytes("ohm.setting:" + name)).AsSpan(0, 16));

    #endregion

    #region Actions - Changing

    /// The entry once the person set it to `value` in `version`, having seen
    /// what `held`, this device's entry, had.
    public static SettingEntry Set(string name, JsonObject? value, SyncVersion version, SettingEntry? held) {
        var members = (value ?? []).Select(member => member.Key).Union((held?.Value ?? []).Select(member => member.Key));
        var changed = members.Where(member => !JsonNode.DeepEquals(value?[member], held?.Value?[member]))
            .Aggregate(held?.Changed ?? ImmutableSortedDictionary<string, SyncVersion>.Empty, (all, member) => all.SetItem(member, version));
        return new(name, value, version, changed, Having(held?.Seen ?? ImmutableSortedDictionary<Guid, ulong>.Empty, version));
    }

    /// Whether the version that wrote this had seen `version`.
    private bool HasSeen(SyncVersion version) => Seen.GetValueOrDefault(version.DeviceId) >= version.Clock;

    private static ImmutableSortedDictionary<Guid, ulong> Having(ImmutableSortedDictionary<Guid, ulong> seen, SyncVersion version) =>
        seen.SetItem(version.DeviceId, Math.Max(seen.GetValueOrDefault(version.DeviceId), version.Clock));

    #endregion

    #region Actions - Merging

    /// What this device holds after `other`, another device's copy, arrived.
    /// What neither copy is, or an older one that stands, is written as
    /// `next`, so every device that holds either takes it. `unite` answers the
    /// pieces of the lines of two texts, the later first.
    public SettingEntry Merging(SettingEntry other, Func<SyncVersion> next, Func<JsonArray, JsonArray, JsonArray> unite) {
        if (other.HasSeen(Version)) return other;
        if (HasSeen(other.Version)) return this;
        var (later, earlier) = Version.CompareTo(other.Version) > 0 ? (this, other) : (other, this);
        if (earlier.Value is null) return later;
        var (value, changed) = later.Value is null ? (earlier.Value, earlier.Changed) : later.Joining(earlier, unite);
        if (JsonNode.DeepEquals(value, later.Value)) return later;
        var version = next();
        var seen = earlier.Seen.Aggregate(later.Seen, (all, entry) => Having(all, new(entry.Value, entry.Key)));
        return new(Name, value, version, changed, Having(seen, version));
    }

    /// Each member as the copy that changed it last has it, but a text both
    /// hold with the lines of both.
    private (JsonObject Value, ImmutableSortedDictionary<string, SyncVersion> Changed) Joining(SettingEntry earlier,
        Func<JsonArray, JsonArray, JsonArray> unite) {
        var value = new JsonObject();
        var changed = Changed;
        foreach (string member in Changed.Keys.Union(earlier.Changed.Keys)) {
            var (mine, others) = (Changed.GetValueOrDefault(member, Never), earlier.Changed.GetValueOrDefault(member, Never));
            var latest = mine.CompareTo(others) < 0 ? earlier : this;
            changed = changed.SetItem(member, latest.Changed[member]);
            var kept = member == Text && Value![Text] is JsonArray text && earlier.Value![Text] is JsonArray second && !JsonNode.DeepEquals(text, second)
                ? unite(text, second) : latest.Value![member];
            if (kept is not null) value[member] = kept.DeepClone();
        }
        return (value, changed);
    }

    #endregion

    #region Actions - Coding

    /// The entry as a record's body carries it.
    public JsonObject Encoded() => new() {
        [NameKey] = Name,
        [ValueKey] = Value?.DeepClone(),
        [ChangedKey] = new JsonObject(Changed.Select(entry => KeyValuePair.Create(entry.Key, (JsonNode?)Encoded(entry.Value)))),
        [SeenKey] = new JsonObject(Seen.Select(entry => KeyValuePair.Create(entry.Key.ToString("D"), (JsonNode?)entry.Value)))
    };

    /// The entry `body` carries as `version`, or null when it does not read.
    public static SettingEntry? Decoded(JsonNode? body, SyncVersion version) {
        try {
            var name = body![NameKey]!.GetValue<string>();
            var changed = body[ChangedKey]!.AsObject().ToImmutableSortedDictionary(entry => entry.Key, entry => DecodedVersion(entry.Value!));
            var seen = body[SeenKey]!.AsObject().ToImmutableSortedDictionary(entry => Guid.Parse(entry.Key), entry => entry.Value!.GetValue<ulong>());
            var entry = new SettingEntry(name, body[ValueKey]?.DeepClone().AsObject(), version, changed, Having(seen, version));
            return entry.Pieces.All(piece => piece != Guid.Empty) ? entry : null;
        } catch (Exception error) when (error is JsonException or InvalidOperationException or FormatException or NullReferenceException) {
            return null;
        }
    }

    internal static string Encoded(SyncVersion version) => $"{version.Clock}@{version.DeviceId:D}";

    internal static SyncVersion DecodedVersion(JsonNode version) {
        var parts = version.GetValue<string>().Split('@', 2);
        return new(ulong.Parse(parts[0], System.Globalization.CultureInfo.InvariantCulture), Guid.Parse(parts[^1]));
    }

    #endregion
}
