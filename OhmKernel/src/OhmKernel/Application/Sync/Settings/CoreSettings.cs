using System.Text.Json.Nodes;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// How the app behaves in every Space: what it opens with, how tabs close and
/// open, translation, spelling, video and the command palette. Where among the
/// tabs a new one opens follows the layout of a device's windows, so it stays.
internal sealed class BehaviorSettings(OhmApp app) : SettingsArea("app/") {
    #region Static Variables

    private static readonly JsonObject Starting = StoredSessionCodec.Encode(AppPreferences.Default);

    #endregion

    #region Variables

    /// Not while the session is the seed a first launch made, which taking a
    /// choice on would make the person's own.
    public override bool IsReady => app.Device.Persistent() is (_, var session) && !session.IsDisposableSeed && Preferences is not null;

    private AppPreferences? Preferences => app.Device.PersistentPreferences();

    #endregion

    #region Actions - Settings

    public override void Read(Dictionary<string, JsonObject> values, HashSet<string> withheld, Func<string, bool> isKept) {
        foreach (var (key, value) in StoredSessionCodec.Encode(Preferences!))
            if (key != StoredSessionCodec.Key.NewTabPosition && !JsonNode.DeepEquals(value, Starting[key])) values[Prefix + key] = One(value);
    }

    public override IReadOnlyList<Change> Take(IReadOnlyDictionary<string, JsonObject?> changed) {
        var preferences = StoredSessionCodec.Encode(Preferences!);
        foreach (var (name, value) in changed) {
            string key = name[Prefix.Length..];
            preferences.Remove(key);
            if ((value?[Is] ?? Starting[key]) is { } kept) preferences[key] = kept.DeepClone();
        }
        return app.Send(new SetAppPreferences(app.Device.PersistentWorkspace!.Value, StoredSessionCodec.DecodeAppPreferences(preferences)));
    }

    #endregion
}

/// The search engines: the two defaults, whether they suggest, how each
/// built-in was set up and the ones the person added. The language and region
/// are the device's own.
internal sealed class SearchSettings(OhmApp app) : SettingsArea("search/") {
    #region Static Variables

    private const string BuiltIns = "builtIns";
    private const string Custom = "custom";
    private static readonly string[] Choices = ["default", "private", "suggestions"];
    private static readonly JsonObject Starting = Document(SearchCatalog.Starting(language: null, region: null));

    #endregion

    #region Variables

    public override bool IsReady => app.Device.KeepsSearchCatalog;

    #endregion

    #region Actions - Settings

    public override void Read(Dictionary<string, JsonObject> values, HashSet<string> withheld, Func<string, bool> isKept) {
        var catalog = Document(app.Device.SearchCatalog);
        foreach (string choice in Choices)
            if (!JsonNode.DeepEquals(catalog[choice], Starting[choice])) values[Prefix + choice] = One(catalog[choice]);
        foreach (var (list, key) in new[] { (BuiltIns, "name"), (Custom, "id") })
            foreach (var provider in catalog[list]!.AsArray())
                values[$"{Prefix}{list}/{provider![key]}"] = provider.DeepClone().AsObject();
    }

    public override IReadOnlyList<Change> Take(IReadOnlyDictionary<string, JsonObject?> changed) {
        var catalog = Document(app.Device.SearchCatalog);
        foreach (var (name, value) in changed) {
            var parts = name[Prefix.Length..].Split('/', 2);
            if (parts.Length == 1) {
                if (Choices.Contains(parts[0])) catalog[parts[0]] = (value?[Is] ?? Starting[parts[0]])?.DeepClone();
                continue;
            }
            if (catalog[parts[0]] is not JsonArray providers) continue;
            string key = parts[0] == Custom ? "id" : "name";
            foreach (var held in providers.Where(provider => provider![key]!.GetValue<string>() == parts[1]).ToList()) providers.Remove(held);
            if (value is not null) providers.Add((JsonNode)value.DeepClone());
        }
        return SearchCatalogDocument.Read(catalog.ToJsonString()) is { } revised
            ? app.Turn(changes => app.Device.ReviseSearchCatalog(changes, _ => revised)) : [];
    }

    private static JsonObject Document(SearchCatalog catalog) => JsonNode.Parse(SearchCatalogDocument.Write(catalog))!.AsObject();

    #endregion
}

/// How links behave. Where a link opens is not here: a route, a remembered
/// site and the chosen Space each name a Space, which may be locked.
internal sealed class LinkSettings(OhmApp app) : SettingsArea("links/") {
    #region Static Variables

    private const string PeekModifier = "peekModifier";
    private const string Archive = "quickWindowArchive";

    #endregion

    #region Variables

    public override bool IsReady => true;

    #endregion

    #region Actions - Settings

    public override void Read(Dictionary<string, JsonObject> values, HashSet<string> withheld, Func<string, bool> isKept) {
        var (links, starting) = (app.Device.Links, LinkPreferences.Default);
        foreach (var behavior in LinkBehavior.All)
            if (behavior.IsOn(links) != behavior.IsOn(starting)) values[Prefix + behavior.Name] = One(behavior.IsOn(links));
        if (links.PeekModifier != starting.PeekModifier) values[Prefix + PeekModifier] = One(links.PeekModifier.Name);
        if (links.ArchivePolicy != starting.ArchivePolicy) values[Prefix + Archive] = One(links.ArchivePolicy.Name);
    }

    public override IReadOnlyList<Change> Take(IReadOnlyDictionary<string, JsonObject?> changed) =>
        app.Turn(changes => app.Device.ReviseLinks(changes, links => {
            var starting = LinkPreferences.Default;
            foreach (var (name, value) in changed) {
                string key = name[Prefix.Length..];
                if (LinkBehavior.Named(key) is { } behavior)
                    links = behavior.Setting(links, value?[Is]?.GetValue<bool>() ?? behavior.IsOn(starting));
                else if (key == PeekModifier)
                    links = links with { PeekModifier = LinkPeekModifier.Named(value?[Is]?.GetValue<string>()) ?? starting.PeekModifier };
                else if (key == Archive)
                    links = links with { ArchivePolicy = QuickWindowArchivePolicy.Named(value?[Is]?.GetValue<string>()) ?? starting.ArchivePolicy };
            }
            return links;
        }));

    #endregion
}

/// The keyboard shortcuts the person changed, by command.
internal sealed class ShortcutSettings(OhmApp app) : SettingsArea("shortcuts/") {
    #region Static Variables

    private const string Chord = "chord";
    private const string Key = "key";
    private const string IsSpecial = "isSpecial";
    private const string Modifiers = "modifiers";
    private const string Preference = "preference";

    #endregion

    #region Variables

    public override bool IsReady => true;

    #endregion

    #region Actions - Settings

    public override void Read(Dictionary<string, JsonObject> values, HashSet<string> withheld, Func<string, bool> isKept) {
        var shortcuts = app.Device.ShortcutOverrides;
        foreach (var (command, chord) in shortcuts.Chords)
            values[Prefix + command] = new() {
                // A command without a chord answers to none.
                [Chord] = chord is null ? new JsonObject()
                    : new JsonObject { [Key] = chord.Key, [IsSpecial] = chord.IsSpecial, [Modifiers] = chord.Modifiers }
            };
        foreach (var (command, preference) in shortcuts.Preferences) {
            if (!values.TryGetValue(Prefix + command, out var value)) values[Prefix + command] = value = [];
            value[Preference] = preference.Name;
        }
    }

    public override IReadOnlyList<Change> Take(IReadOnlyDictionary<string, JsonObject?> changed) => app.Turn(changes => {
        var turn = new ShortcutTurn(changes, Engines.OfferedCommands(app.RegisteredEngines(), app.Device.Platform));
        app.Device.ReviseShortcuts(turn, held => {
            var chords = held.Chords.Where(entry => !changed.ContainsKey(Prefix + entry.Key)).ToList();
            var preferences = held.Preferences.Where(entry => !changed.ContainsKey(Prefix + entry.Key)).ToList();
            foreach (var (name, value) in changed) {
                string command = name[Prefix.Length..];
                if (value?[Chord] is JsonObject chord) chords.Add(new(command, Read(chord)));
                if (ShortcutPreference.Named(value?[Preference]?.GetValue<string>()) is { } preference) preferences.Add(new(command, preference));
            }
            return ShortcutOverrides.Restore(chords, preferences);
        });
    });

    private static ShortcutChord? Read(JsonObject chord) {
        if (chord[Key]?.GetValue<string>() is not { Length: > 0 and <= ShortcutChord.MaximumCharacterLength } key) return null;
        int modifiers = chord[Modifiers]?.GetValue<int>() ?? 0;
        return chord[IsSpecial]?.GetValue<bool>() == true ? ShortcutChord.Special(key, modifiers) : ShortcutChord.Character(key, modifiers);
    }

    #endregion
}
