using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Everything the person chose for ad blocking, as the one JSON file the
/// settings export and import: the built-in lists by name, their own lists,
/// with the text of the ones that have no address, their filters, how lists
/// update, and the sites with blocking off.
internal sealed record FilterBackup(bool BlocksContent, IReadOnlyDictionary<FilterList, bool> Choices,
    IReadOnlyList<(CustomFilterList List, string? Text)> CustomLists, string CustomFilters, FilterUpdateSchedule Schedule,
    IReadOnlyList<SiteOrigin> Sites, IReadOnlyDictionary<Guid, FilterListScope> Scopes,
    IReadOnlySet<Guid> HeldLists) {
    #region Static Variables

    private const int Version = 1;

    #endregion

    #region Actions - Coding

    public string Encoded() => new JsonObject {
        ["ohmAdBlocker"] = Version,
        ["isOn"] = BlocksContent,
        ["lists"] = new JsonObject(Choices.Select(choice =>
            KeyValuePair.Create<string, JsonNode?>(choice.Key.Name, choice.Value))),
        ["customLists"] = new JsonArray([.. CustomLists.Select(entry => new JsonObject {
            ["url"] = entry.List.Url, ["isOn"] = entry.List.IsOn, ["name"] = entry.List.Name, ["summary"] = entry.List.Summary,
            ["category"] = entry.List.Group.Name, ["text"] = entry.Text, ["id"] = entry.List.Id.ToString()
        })]),
        ["myFilters"] = CustomFilters,
        ["updates"] = Schedule.Name,
        ["websites"] = new JsonObject(Scopes.Select(scope => KeyValuePair.Create<string, JsonNode?>(scope.Key.ToString(), Encoded(scope.Value)))),
        ["notUpdated"] = new JsonArray([.. HeldLists.Select(id => JsonValue.Create(id.ToString()))]),
        ["pausedSites"] = new JsonArray([.. Sites.Select(site => new JsonObject {
            ["scheme"] = site.Scheme, ["host"] = site.Host, ["port"] = site.Port
        })])
    }.ToJsonString();

    /// The backup `text` holds. Throws `Rejected` for a file that is none. A
    /// list this build does not know is left out.
    public static FilterBackup Decoded(string text) {
        try {
            if (JsonNode.Parse(text) is not JsonObject backup || backup["ohmAdBlocker"]?.GetValue<int>() is not Version)
                throw new Rejected(new FilterBackupInvalid());
            var choices = new Dictionary<FilterList, bool>();
            foreach (var (name, isOn) in backup["lists"]?.AsObject() ?? [])
                if (FilterList.Named(name) is { } list && isOn is not null) choices[list] = isOn.GetValue<bool>();
            return new(backup["isOn"]?.GetValue<bool>() ?? true, choices,
                [.. (backup["customLists"]?.AsArray() ?? []).OfType<JsonObject>().Select(CustomList).DistinctBy(entry => entry.List.Id)],
                backup["myFilters"]?.GetValue<string>() ?? "",
                FilterUpdateSchedule.Named(backup["updates"]?.GetValue<string>()) ?? FilterUpdateSchedule.Automatic,
                [.. (backup["pausedSites"]?.AsArray() ?? []).OfType<JsonObject>().Select(site => new SiteOrigin(
                    site["scheme"]?.GetValue<string>() ?? "", site["host"]?.GetValue<string>() ?? "", site["port"]?.GetValue<int>() ?? 0))
                    .Where(site => site.IsValid)],
                (backup["websites"]?.AsObject() ?? []).Where(entry => Guid.TryParse(entry.Key, out _))
                    .ToDictionary(entry => Guid.Parse(entry.Key), entry => Scope(entry.Value)),
                (backup["notUpdated"]?.AsArray() ?? []).Select(id => Guid.Parse(id!.GetValue<string>())).ToHashSet());
        } catch (Exception error) when (error is JsonException or InvalidOperationException or FormatException) {
            throw new Rejected(new FilterBackupInvalid());
        }
    }

    private static (CustomFilterList List, string? Text) CustomList(JsonObject entry) {
        var id = Guid.TryParse(entry["id"]?.GetValue<string>(), out var kept) ? kept : Guid.NewGuid();
        var group = FilterListGroup.Named(entry["category"]?.GetValue<string>()) ?? FilterListGroup.Custom;
        var list = new CustomFilterList(id, entry["url"]?.GetValue<string>(), entry["isOn"]?.GetValue<bool>() ?? true,
            entry["name"]?.GetValue<string>(), entry["summary"]?.GetValue<string>(), group);
        return (list, entry["text"]?.GetValue<string>());
    }

    private static JsonObject Encoded(FilterListScope scope) => new() {
        ["applies"] = scope.Reach.Name,
        ["sites"] = string.Join(',', scope.Sites)
    };

    private static FilterListScope Scope(JsonNode? entry) => new(
        FilterListReach.Named(entry?["applies"]?.GetValue<string>()) ?? FilterListReach.Everywhere,
        (entry?["sites"]?.GetValue<string>() ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries));

    #endregion
}
