using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The Ad Blocker as sync names it: whether it is off and how it updates, each
/// list turned against how it starts, the lists the person added, their own
/// filters and the sites it is paused on. A list added by its address is named
/// by it, and travels without its rules, which each device downloads.
///
/// A list for phones is named for the kind of device that chose it, so phones
/// follow phones and computers follow computers, and neither turns one on for
/// the other. A site paused from a locked Space stays here.
internal sealed class AdBlockerSettings(OhmApp app, SettingTexts texts) : SettingsArea(Area) {
    #region Static Variables

    /// How the name of every setting of the Ad Blocker begins.
    public const string Area = "ad-blocker/";

    private const string Blocking = "blocking";
    private const string Lists = "list/";
    private const string Addresses = "address/";
    private const string Texts = "text/";
    private const string MyFilters = "my-filters";
    private const string Paused = "paused/";
    private const string IsOff = "isOff";
    private const string Updates = "updates";
    private const string IsOn = "isOn";
    private const string Holds = "holds";
    private const string Applies = "applies";
    private const string Sites = "sites";
    private const string Called = "name";
    private const string Summary = "summary";
    private const string Category = "category";
    private const string Title = "title";
    private const string Space = "space";

    #endregion

    #region Variables

    /// The pieces each text was cut into last, so one is cut again only once it changed.
    private readonly Dictionary<string, (string Mark, JsonArray Pieces)> cut = [];

    /// The kinds of device a list for phones is named for: this one's, and the other.
    private string Mine => app.Device.Platform == DevicePlatform.Mobile ? "phone/" : "computer/";
    private string Others => app.Device.Platform == DevicePlatform.Mobile ? "computer/" : "phone/";

    public override bool IsReady => app.Device.PersistentWorkspace is not null;

    #endregion

    #region Actions - Naming

    public override bool Owns(string name) => base.Owns(name) && !name.StartsWith(Prefix + Others, StringComparison.Ordinal);

    private string NameOf(FilterList list) => Prefix + (list.IsForPhones ? Mine : "") + Lists + list.Name;

    private string NameOf(CustomFilterList list) => Prefix + (list.Url is { } url ? Addresses + url : Texts + list.Id.ToString("D"));

    /// The longest the text the setting `name` holds may be.
    public int MaximumBytes(string name) =>
        name == Prefix + MyFilters ? Device.MaximumCustomFiltersBytes : FilterLibrary.MaximumListBytes;

    #endregion

    #region Actions - Reading

    public override void Read(Dictionary<string, JsonObject> values, HashSet<string> withheld, Func<string, bool> isKept) {
        var chosen = app.Device.SyncedFilterChoices;
        var blocking = new JsonObject();
        if (!chosen.BlocksContent) blocking[IsOff] = true;
        if (chosen.Schedule != FilterUpdateSchedule.Automatic) blocking[Updates] = chosen.Schedule.Name;
        if (blocking.Count > 0) values[Prefix + Blocking] = blocking;
        foreach (var list in FilterList.All) {
            string name = NameOf(list);
            var value = Shared(FilterLibrary.IdOf(list), chosen);
            if (chosen.Choices.TryGetValue(list, out bool isOn)) value[IsOn] = isOn;
            else if (isKept(name)) value[IsOn] = app.Filters.StartsOn(list);
            if (value.Count > 0) values[name] = value;
        }
        foreach (var list in chosen.CustomLists) {
            var value = Shared(list.Id, chosen);
            value[IsOn] = list.IsOn;
            value[Category] = list.Group.Name;
            if (list.Name is { } called) value[Called] = called;
            if (list.Summary is { } summary) value[Summary] = summary;
            if (list.Url is null) {
                if (Kept(list) is not var (mark, title)) {
                    // Its rules are lost here, which removes them nowhere else.
                    withheld.Add(NameOf(list));
                    continue;
                }
                value[Title] = title;
                value[SettingEntry.Text] = Cut(NameOf(list), mark, () => app.Filters.Text(list.Id) ?? "");
            }
            values[NameOf(list)] = value;
        }
        if (chosen.CustomFilters.Length > 0)
            values[Prefix + MyFilters] = new() { [SettingEntry.Text] = Cut(Prefix + MyFilters, chosen.CustomFilters, () => chosen.CustomFilters) };
        foreach (var site in app.Device.KeptBlockingSites) {
            string name = $"{Prefix}{Paused}{site.Origin.Scheme}://{site.Origin.Host}:{site.Origin.Port}";
            if (app.Device.Settings(site.SpaceId)?.RequiresAuthentication == true) withheld.Add(name);
            else values[name] = new() { [Space] = site.SpaceId.ToString("D") };
        }
    }

    /// What tells the text of `list`, one added as text, from another, and what
    /// it is titled: taken back from what sync last said of it when the device
    /// lost its copy, or null when neither has it.
    private (string Mark, string? Title)? Kept(CustomFilterList list) {
        if (app.Filters.Kept(list.Id) is { } kept) return kept;
        if (app.Device.SettingsLedger[SettingEntry.IdOf(NameOf(list))]?.Entry?.Value is not { } value
            || value[SettingEntry.Text] is not JsonArray pieces || texts.Read(pieces) is not { Length: > 0 } text) return null;
        app.Filters.Keep(list.Id, value[Title]?.GetValue<string>() ?? "", text);
        app.Filters.SubscriptionsChanged();
        return app.Filters.Kept(list.Id);
    }

    /// What a catalog list and an added one both have: whether it stays as it
    /// is, and the sites it applies on.
    private static JsonObject Shared(Guid id, FilterPreferences chosen) {
        var value = new JsonObject();
        if (chosen.HeldLists.Contains(id)) value[Holds] = true;
        if (chosen.Scopes.GetValueOrDefault(id) is { } scope) {
            value[Applies] = scope.Reach.Name;
            value[Sites] = string.Join(',', scope.Sites);
        }
        return value;
    }

    /// The pieces of the text `read` answers, which `mark` tells from another.
    private JsonNode Cut(string name, string mark, Func<string> read) {
        if (!cut.TryGetValue(name, out var last) || last.Mark != mark) cut[name] = last = (mark, texts.Keep(read()));
        return last.Pieces.DeepClone();
    }

    #endregion

    #region Actions - Taking on

    public override IReadOnlyList<Change> Take(IReadOnlyDictionary<string, JsonObject?> changed) {
        var device = app.Device;
        IReadOnlyList<Change> published = app.ChangeFilterSubscriptions(() => {
            foreach (var list in FilterList.All) {
                if (!changed.TryGetValue(NameOf(list), out var value)) continue;
                _ = device.ChooseFilterLists([(list, value?[IsOn]?.GetValue<bool>() ?? app.Filters.StartsOn(list))], app.Filters.StartsOn);
                TakeShared(FilterLibrary.IdOf(list), value);
            }
            foreach (var (name, value) in changed)
                if (name.StartsWith(Prefix + Addresses, StringComparison.Ordinal) || name.StartsWith(Prefix + Texts, StringComparison.Ordinal))
                    TakeAdded(name, value);
            if (changed.TryGetValue(Prefix + MyFilters, out var filters))
                _ = device.SetCustomFilters(filters?[SettingEntry.Text] is JsonArray pieces ? texts.Read(pieces) ?? "" : "");
            if (changed.TryGetValue(Prefix + Blocking, out var blocking)) _ = device.SetBlocksContent(blocking?[IsOff]?.GetValue<bool>() != true);
            return true;
        });
        if (changed.TryGetValue(Prefix + Blocking, out var updates))
            published = [.. published, .. app.ChangeFilterSchedule(() => device.SetFilterSchedule(
                FilterUpdateSchedule.Named(updates?[Updates]?.GetValue<string>()) ?? FilterUpdateSchedule.Automatic))];
        var sites = changed.Where(entry => entry.Key.StartsWith(Prefix + Paused, StringComparison.Ordinal)).ToList();
        if (sites.Count == 0) return published;
        return [.. published, .. app.Turn(feed => {
            foreach (var (name, value) in sites)
                if (Uri.TryCreate(name[(Prefix + Paused).Length..], UriKind.Absolute, out var address))
                    device.TakePausedSite(new(address.Scheme, address.Host, address.Port), Identity(value?[Space]), isPaused: value is not null, feed);
        })];
    }

    private void TakeShared(Guid id, JsonObject? value) {
        _ = app.Device.SetFilterListUpdates(id, value?[Holds]?.GetValue<bool>() != true);
        _ = app.Device.SetFilterListScope(id, new(FilterListReach.Named(value?[Applies]?.GetValue<string>()) ?? FilterListReach.Everywhere,
            (value?[Sites]?.GetValue<string>() ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries)));
    }

    /// A list the person added elsewhere, changed there or removed there. Every
    /// one arrives, however many this device has: the most a person may add
    /// limits adding.
    private void TakeAdded(string name, JsonObject? value) {
        string? url = name.StartsWith(Prefix + Addresses, StringComparison.Ordinal) ? name[(Prefix + Addresses).Length..] : null;
        var id = url is null ? Guid.Parse(name[(Prefix + Texts).Length..])
            : app.Device.FilterChoices.CustomLists.FirstOrDefault(list => list.Url == url)?.Id ?? SettingEntry.IdOf(name);
        if (value is null) {
            _ = app.Device.RemoveCustomFilterList(id);
            return;
        }
        _ = app.Device.AddCustomFilterList(id, url, isSynced: true);
        _ = app.Device.ChooseCustomFilterList(id, value[IsOn]?.GetValue<bool>() ?? true);
        _ = app.Device.DescribeCustomFilterList(id, value[Called]?.GetValue<string>(), value[Summary]?.GetValue<string>(),
            FilterListGroup.Named(value[Category]?.GetValue<string>()) ?? FilterListGroup.Custom);
        TakeShared(id, value);
        if (value[SettingEntry.Text] is JsonArray pieces && texts.Read(pieces) is { } text)
            app.Filters.Keep(id, value[Title]?.GetValue<string>() ?? "", text);
    }

    /// Removes each list whose rules another added as text already has, as
    /// when the person added one file on two devices, and answers what changed.
    /// Every device keeps the same one of them.
    public IReadOnlyList<Change> RemoveDoubles() {
        var doubles = app.Device.FilterChoices.CustomLists.Where(list => list.Url is null)
            .Select(list => (list.Id, app.Filters.Kept(list.Id)?.Mark)).Where(list => list.Mark is not null)
            .GroupBy(list => list.Mark).SelectMany(same => same.OrderBy(list => list.Id).Skip(1)).Select(list => list.Id).ToList();
        return doubles.Count == 0 ? [] : app.ChangeFilterSubscriptions(() => doubles.Aggregate(false, (any, id) =>
            app.Device.RemoveCustomFilterList(id) | any));
    }

    private static Guid Identity(JsonNode? value) => Guid.TryParse(value?.GetValue<string>(), out var id) ? id : Guid.Empty;

    #endregion
}
