using System.Text;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Ad blocking state for this device, all of it the person's own choices:
/// whether Ohm blocks, the catalog lists that differ from what they start as,
/// the lists they added, their filters, how lists update, and the sites where
/// blocking is turned off. Not thread-safe: the device lock guards it.
internal sealed class ContentBlockingLedger {
    #region Static Variables

    /// The most filter lists the person may add.
    public const int MaximumCustomFilterLists = 30;
    /// The longest address a custom filter list may have.
    public const int MaximumFilterListAddressLength = 2_048;
    /// The longest name or description the person may give a list.
    public const int MaximumDescriptionLength = 200;
    /// The longest the person's own filters may be.
    public const int MaximumCustomFiltersBytes = 512 * 1024;

    #endregion

    #region Variables

    private bool? blocksContent;
    private readonly Dictionary<FilterList, bool> filterListChoices = [];
    private readonly List<CustomFilterList> customFilterLists = [];
    private string customFilters = "";
    private FilterUpdateSchedule schedule = FilterUpdateSchedule.Automatic;
    private readonly HashSet<Guid> heldLists = [];
    private readonly Dictionary<Guid, FilterListScope> scopes = [];
    private readonly List<SiteContentBlocking> keptBlockingSites = [];
    private readonly List<SiteContentBlocking> passingBlockingSites = [];

    /// Whether Ohm blocks, or null before the person or the first launch chose.
    public bool? BlocksContent => blocksContent;

    /// How often the lists update.
    public FilterUpdateSchedule Schedule => schedule;

    /// The lists that stay as they are until the person updates them.
    public IReadOnlySet<Guid> HeldLists => heldLists.ToHashSet();

    /// The websites each list applies on, for the ones that don't on all.
    public IReadOnlyDictionary<Guid, FilterListScope> Scopes => new Dictionary<Guid, FilterListScope>(scopes);

    /// The catalog lists that differ from what they start as.
    public IReadOnlyDictionary<FilterList, bool> FilterListChoices => new Dictionary<FilterList, bool>(filterListChoices);

    /// The custom filter lists in the order added.
    public IReadOnlyList<CustomFilterList> CustomFilterLists => [.. customFilterLists];

    /// The person's own filters.
    public string CustomFilters => customFilters;

    /// Sites turned off from persistent Spaces, kept in the device store.
    public IReadOnlyList<SiteContentBlocking> PersistentBlockingSites => [.. keptBlockingSites];

    /// Every site where Ohm blocks nothing.
    public IReadOnlyList<SiteContentBlocking> BlockingSites => [.. keptBlockingSites, .. passingBlockingSites];

    #endregion

    #region Actions - Restoration

    /// Takes the device store's choices and sites at launch.
    public void Restore(DeviceRecords records) {
        blocksContent = records.BlocksContent;
        schedule = records.FilterSchedule;
        heldLists.Clear();
        heldLists.UnionWith(records.HeldFilterLists);
        scopes.Clear();
        foreach (var (id, scope) in records.FilterListScopes) scopes[id] = scope;
        filterListChoices.Clear();
        foreach (var (list, isOn) in records.FilterListChoices) filterListChoices[list] = isOn;
        customFilterLists.Clear();
        customFilterLists.AddRange(records.CustomFilterLists.DistinctBy(list => list.Id));
        customFilters = records.CustomFilters;
        keptBlockingSites.Clear();
        keptBlockingSites.AddRange(records.BlockingSites.Distinct());
    }

    /// Adopts `adopted` when nothing has been recorded yet. Answers whether it
    /// was recorded.
    public bool AdoptIfUnset(bool adopted) {
        if (blocksContent is not null) return false;
        blocksContent = adopted;
        return true;
    }

    #endregion

    #region Actions - Filter lists

    /// Snapshot of filtering choices for `FilterLibrary`.
    public FilterPreferences Preferences(bool resolved, bool cleansCopiedLinks) =>
        new(resolved, FilterListChoices, CustomFilterLists, customFilters, cleansCopiedLinks, schedule, HeldLists, Scopes);

    /// Turns blocking on or off, and leaves the lists as they are. Answers
    /// whether anything changed, from `current`.
    public bool SetBlocksContent(bool blocks, bool current) {
        if (blocks == current) return false;
        blocksContent = blocks;
        return true;
    }

    /// Turns `list`, which starts on or off as `startsOn` says, on or off: a
    /// choice is kept only while it differs. Answers whether anything changed.
    public bool ChooseFilterList(FilterList list, bool isOn, bool startsOn) {
        if (isOn == startsOn) return filterListChoices.Remove(list);
        if (filterListChoices.ContainsKey(list)) return false;
        filterListChoices[list] = isOn;
        return true;
    }

    /// Every catalog list as it starts. Answers whether anything changed.
    public bool ResetFilterLists() {
        bool isMine(Guid id) => customFilterLists.Any(list => list.Id == id);
        var scoped = scopes.Keys.Where(id => !isMine(id)).ToList();
        if (heldLists.RemoveWhere(id => !isMine(id)) + scoped.Count + filterListChoices.Count == 0) return false;
        foreach (var id in scoped) scopes.Remove(id);
        filterListChoices.Clear();
        return true;
    }

    /// Updates the lists as often as `next` says. Answers whether that changed.
    public bool SetSchedule(FilterUpdateSchedule next) {
        if (schedule == next) return false;
        schedule = next;
        return true;
    }

    /// Lets the list `id` update by itself, or keeps it as it is. Answers
    /// whether that changed.
    public bool SetUpdates(Guid id, bool updates) => updates ? heldLists.Remove(id) : heldLists.Add(id);

    /// The https address `url` names, a list's own or a subscription link's,
    /// such as `abp:subscribe?location=…`, or null when it names none the core
    /// can download.
    internal static string? Address(string url) =>
        Subscribed(url.Trim()) is { Length: <= MaximumFilterListAddressLength } address && Uri.TryCreate(address, UriKind.Absolute, out var parsed)
        && WebScheme.Spelled(parsed.Scheme) == WebScheme.Https && !string.IsNullOrEmpty(parsed.Host) ? parsed.AbsoluteUri : null;

    /// Applies the list `id` on the websites `scope` says alone. Answers whether
    /// that changed.
    public bool SetScope(Guid id, FilterListScope scope) {
        var wanted = scope.Normalized();
        if ((scopes.GetValueOrDefault(id) ?? FilterListScope.Everywhere) == wanted) return false;
        if (wanted == FilterListScope.Everywhere) scopes.Remove(id);
        else scopes[id] = wanted;
        return true;
    }

    private static string Subscribed(string url) {
        if (!url.Contains(":subscribe?", StringComparison.OrdinalIgnoreCase) && !url.Contains("://subscribe", StringComparison.OrdinalIgnoreCase))
            return url;
        var location = url[(url.IndexOf('?') + 1)..].Replace("&amp;", "&", StringComparison.OrdinalIgnoreCase).Split('&')
            .FirstOrDefault(item => item.StartsWith("location=", StringComparison.OrdinalIgnoreCase));
        return location is null ? url : Uri.UnescapeDataString(location["location=".Length..]);
    }

    /// Whether `url` can be added as a custom filter list now, or why not.
    public CustomFilterListCheck CheckCustomFilterList(string url) {
        if (Address(url) is not { } address)
            return new CustomFilterListRejected(new SettingsLabelText(SettingsLabel.EnterHttpsAddress));
        if (customFilterLists.Any(list => list.Url == address)) return new CustomFilterListReady();
        if (customFilterLists.Count >= MaximumCustomFilterLists)
            return new CustomFilterListRejected(new SettingsCountText(SettingsLabel.CustomFilterListLimitReached,
                MaximumCustomFilterLists));
        return new CustomFilterListReady();
    }

    /// Adds the list at `url`, or one added as text without one, as `id`, on.
    /// Answers whether anything changed. The most lists limits adding one, not
    /// one that `isSynced` from another device.
    public bool AddCustomFilterList(Guid id, string? url, bool isSynced = false) {
        var address = url is null ? null : Address(url) ?? throw new Rejected(new FilterListAddressInvalid(url));
        if (customFilterLists.Any(list => list.Id == id || address is not null && list.Url == address)) return false;
        if (!isSynced && customFilterLists.Count >= MaximumCustomFilterLists)
            throw new Rejected(new CustomFilterListLimitReached(MaximumCustomFilterLists));
        customFilterLists.Add(new(id, address, IsOn: true, Name: null, Summary: null, FilterListGroup.Custom));
        return true;
    }

    /// Removes the custom list `id`. Answers whether it was present.
    public bool RemoveCustomFilterList(Guid id) {
        heldLists.Remove(id);
        scopes.Remove(id);
        return customFilterLists.RemoveAll(list => list.Id == id) > 0;
    }

    /// Calls the custom list `id` what the person does, and lists it in
    /// `group`. Answers whether anything changed.
    public bool DescribeCustomFilterList(Guid id, string? name, string? summary, FilterListGroup group) {
        int index = customFilterLists.FindIndex(list => list.Id == id);
        if (index < 0) return false;
        var described = customFilterLists[index] with { Name = Line(name), Summary = Line(summary), Group = group };
        if (described == customFilterLists[index]) return false;
        customFilterLists[index] = described;
        return true;
    }

    /// `text` on one line, or null for nothing.
    private static string? Line(string? text) =>
        text?.ReplaceLineEndings(" ").Trim() is { Length: > 0 } line ? line[..Math.Min(line.Length, MaximumDescriptionLength)] : null;

    /// Turns the custom list `id` on or off. Answers whether anything changed.
    public bool ChooseCustomFilterList(Guid id, bool isOn) {
        int index = customFilterLists.FindIndex(list => list.Id == id);
        if (index < 0 || customFilterLists[index].IsOn == isOn) return false;
        customFilterLists[index] = customFilterLists[index] with { IsOn = isOn };
        return true;
    }

    /// Puts the choices `backup` holds in place of these. Refused, and nothing
    /// changed, when it holds more than this keeps.
    public bool Restore(FilterBackup backup, Func<FilterList, bool> startsOn) {
        if (backup.CustomLists.Count > MaximumCustomFilterLists)
            throw new Rejected(new CustomFilterListLimitReached(MaximumCustomFilterLists));
        foreach (var (list, _) in backup.CustomLists)
            if (list.Url is { } url && Address(url) is null) throw new Rejected(new FilterListAddressInvalid(url));
        SetCustomFilters(backup.CustomFilters);
        blocksContent = backup.BlocksContent;
        schedule = backup.Schedule;
        heldLists.Clear();
        heldLists.UnionWith(backup.HeldLists);
        scopes.Clear();
        foreach (var (id, scope) in backup.Scopes) SetScope(id, scope);
        filterListChoices.Clear();
        foreach (var (list, isOn) in backup.Choices) ChooseFilterList(list, isOn, startsOn(list));
        customFilterLists.Clear();
        foreach (var (list, _) in backup.CustomLists) customFilterLists.Add(list with { Name = Line(list.Name), Summary = Line(list.Summary) });
        return true;
    }

    /// Replaces the person's own filters. Answers whether anything changed.
    public bool SetCustomFilters(string text) {
        if (Encoding.UTF8.GetByteCount(text) > MaximumCustomFiltersBytes)
            throw new Rejected(new CustomFiltersTooLarge(MaximumCustomFiltersBytes));
        if (customFilters == text) return false;
        customFilters = text;
        return true;
    }

    /// Removes the lines of the person's filters that `matches`. Answers
    /// whether any went.
    public bool RemoveCustomFilters(Func<string, bool> matches) {
        var lines = customFilters.Split('\n');
        var kept = lines.Where(line => !matches(line)).ToArray();
        if (kept.Length == lines.Length) return false;
        customFilters = string.Join('\n', kept);
        return true;
    }

    /// Whether a line of the person's filters `matches`.
    public bool HoldsCustomFilter(Func<string, bool> matches) => customFilters.Split('\n').Any(matches);

    /// Adds `rule` as its own line of the person's filters unless present.
    public bool AddCustomFilter(string rule) {
        if (customFilters.Split('\n').Any(line => line.Trim() == rule)) return false;
        var text = customFilters.Length == 0 || customFilters.EndsWith('\n')
            ? customFilters + rule
            : customFilters + "\n" + rule;
        if (Encoding.UTF8.GetByteCount(text) > MaximumCustomFiltersBytes)
            throw new Rejected(new CustomFiltersTooLarge(MaximumCustomFiltersBytes));
        customFilters = text;
        return true;
    }

    #endregion

    #region Actions - Sites

    /// Blocks or unblocks ads on `origin`, recording whether the visible list
    /// changed and whether the persistent store changed.
    public (bool Changed, bool StoresChange) SetBlocking(Guid spaceId, SiteOrigin origin, bool blocks, bool keeps) {
        if (blocks) {
            bool storesChange = keptBlockingSites.RemoveAll(site => site.Origin == origin) > 0;
            bool passingChanged = passingBlockingSites.RemoveAll(site => site.Origin == origin) > 0;
            return (storesChange || passingChanged, storesChange);
        }
        if (keptBlockingSites.Any(site => site.Origin == origin)) return (false, false);
        bool passing = passingBlockingSites.Any(site => site.Origin == origin);
        if (passing && !keeps) return (false, false);
        passingBlockingSites.RemoveAll(site => site.Origin == origin);
        (keeps ? keptBlockingSites : passingBlockingSites).Add(new(spaceId, origin));
        return (true, keeps);
    }

    /// Forgets memory-only site overrides recorded for `spaceId`.
    public bool ForgetPassingSites(Guid spaceId) => passingBlockingSites.RemoveAll(site => site.SpaceId == spaceId) > 0;

    /// Whether `origin` is exempted from blocking.
    public bool IsExempt(SiteOrigin origin) =>
        keptBlockingSites.Concat(passingBlockingSites).Any(site => site.Origin == origin);

    #endregion
}
