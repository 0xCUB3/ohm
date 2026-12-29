using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// The device's filter lists: the copy of each one the core downloaded, when
/// each is due again, and the WebKit content rule lists compiled from the ones
/// the device subscribes to. The copies live as files in a `ContentFilter`
/// folder beside the session file, never in the session, its sync or its
/// recovery checkpoint; a core without a storage directory keeps them in
/// memory. Converting lists into content rules runs on a worker, never under
/// the app's lock, and announces `ContentRuleListsChanged` when the new rules
/// are ready. Until a list arrives, Ohm's own baseline rules block. The
/// library also keeps the link-tracking list up to date, which only cleans
/// copied links.
internal sealed partial class FilterLibrary {
    #region Types

    /// What the device holds of one download: its text's digest, or null
    /// before a download succeeded; the validators that download gave; when the
    /// copy was last brought up to date and when it is due again; how long the
    /// list says a copy stays current; how many attempts in a row failed; and,
    /// for a list, what it calls itself.
    private sealed record Copy(string? Digest, string? EntityTag, string? LastModified, DateTimeOffset? UpdatedAt,
        DateTimeOffset DueAt, TimeSpan Refresh, int Failures, string? Title = null, bool TooLarge = false,
        bool Native = false) {
        #region Types

        /// How the library's state file spells a copy's members.
        private static class Key {
            public const string Digest = "digest";
            public const string EntityTag = "entityTag";
            public const string LastModified = "lastModified";
            public const string UpdatedAt = "updatedAt";
            public const string DueAt = "dueAt";
            public const string Refresh = "refresh";
            public const string Failures = "failures";
            public const string Title = "title";
            public const string TooLarge = "tooLarge";
            public const string Native = "native";
        }

        #endregion

        #region Variables

        /// How the settings say it stands.
        public FilterListHealth Health => TooLarge ? FilterListHealth.TooLarge : Failures > 0 ? FilterListHealth.Failing
            : Digest is null ? FilterListHealth.Waiting : FilterListHealth.Current;

        #endregion

        #region Actions - Coding

        /// The copy as the library's state file keeps it.
        public JsonObject Encoded() => new() {
            [Key.Digest] = Digest,
            [Key.EntityTag] = EntityTag,
            [Key.LastModified] = LastModified,
            [Key.UpdatedAt] = UpdatedAt?.ToUnixTimeSeconds(),
            [Key.DueAt] = DueAt.ToUnixTimeSeconds(),
            [Key.Refresh] = (long)Refresh.TotalSeconds,
            [Key.Failures] = Failures,
            [Key.Title] = Title,
            [Key.TooLarge] = TooLarge,
            [Key.Native] = Native
        };

        /// The copy the state file kept in `state`; a member it lacks takes
        /// its default, and a missing refresh takes `usualRefresh`.
        public static Copy Decoded(JsonObject state, TimeSpan usualRefresh) {
            long? updated = state[Key.UpdatedAt]?.GetValue<long>();
            return new(state[Key.Digest]?.GetValue<string>(), state[Key.EntityTag]?.GetValue<string>(),
                state[Key.LastModified]?.GetValue<string>(), updated is { } seconds ? DateTimeOffset.FromUnixTimeSeconds(seconds) : null,
                DateTimeOffset.FromUnixTimeSeconds(state[Key.DueAt]?.GetValue<long>() ?? 0),
                TimeSpan.FromSeconds(state[Key.Refresh]?.GetValue<long>() ?? (long)usualRefresh.TotalSeconds),
                state[Key.Failures]?.GetValue<int>() ?? 0, state[Key.Title]?.GetValue<string>(),
                state[Key.TooLarge]?.GetValue<bool>() ?? false, state[Key.Native]?.GetValue<bool>() ?? false);
        }

        /// The digest a kept state names, read before the rest so a copy
        /// whose text is gone can be left out.
        public static string? DigestIn(JsonObject state) => state[Key.Digest]?.GetValue<string>();

        #endregion
    }

    /// One thing the library downloads: a catalog list or one the person
    /// added, named on the device by `Name` and on the wire by `Id`. One added
    /// as text comes from nowhere, so it is never downloaded. A download that
    /// failed is asked for at its `Mirror` next, when it has one.
    private sealed record Download(string Name, Guid Id, string? Url, string? Mirror = null) {
        /// Where it comes from after `copy`'s failures.
        public string? Address(Copy? copy) => Mirror is not null && copy?.Failures % 2 == 1 ? Mirror : Url;
    }

    /// One text a compile reads: a list's copy, the resources or the person's
    /// own filters, named with its digest, and the websites it applies on.
    private sealed record Input(string Name, string Digest, FilterListScope? Scope = null) {
        /// How a compile's key names it.
        public override string ToString() => $"{Name}:{Digest}{Scope?.Mark}";
    }

    #endregion

    #region Static Variables

    /// The longest list the core keeps, within the 16 MiB an intent may carry.
    public const int MaximumListBytes = 15 * 1024 * 1024;
    /// The most rules the core takes from one list; a list with more is
    /// refused, as one too large is.
    public const int MaximumListRules = 300_000;

    /// The most rules one compiled list holds, below the 150,000 WebKit
    /// refuses more than.
    internal const int RulesPerList = 140_000;

    /// Names the engine filter's compiler: change it whenever the content
    /// filter's crate changes what lists compile to, so devices compile theirs
    /// again. The keys also hold the baseline rules' digest, so changing those
    /// does too.
    private const string EngineRevision = "adblock-0.13.5+css-validation;own-hiding-only;trusted-chosen;hosts";
    /// Names the WebKit converter: the engine's, and how the content rules are
    /// split into compiled lists, which no saved engine filter depends on.
    private const string RulesRevision = EngineRevision + ";140k-shards;quick-patterns";

    private static readonly string BaselineDigest = Digest(BaselineRules);

    internal const string IdentifierPrefix = "app.ohm.browser.content-filter.";

    /// How the person's own filters are named among the lists' inputs.
    private const string CustomFiltersName = "my-filters";
    /// How the name of every list the person added begins on the device.
    private const string AddedPrefix = "custom-";

    /// The uBlock Origin release whose scriptlets and redirect resources the
    /// filter loads, as Ohm publishes them for download, and how they are
    /// named on the device and on the wire.
    private const string ResourcesRelease = "ublock-resources-1.75.4-worlds";
    /// The SHA-256 of the resources `Scripts/control-plane/ublock-resources`
    /// builds for that release, which the core requires before it loads them:
    /// code it runs in pages comes only from a reviewed pin.
    private const string ResourcesSHA256 = "baac1f376baaf3156c6b5292ceb6b1512227fb6db9896b4f0e9ef300a0515b3b";
    private const string ResourcesName = "resources";
    internal static readonly Guid ResourcesId = new("6f0b8c52-3d1e-4f7a-9a51-7c2d4e8b1f30");
    public const string PublishedResourcesUrl =
        "https://github.com/0xCUB3/ohm/releases/download/" + ResourcesRelease + "/ublock-resources.json";

    /// AdGuard's URL Tracking filter, in its build for uBlock Origin, and how
    /// it is named on the device and on the wire. The device keeps it while
    /// it cleans copied links, whatever level ad blocking blocks at, and reads
    /// only its `$removeparam` filters, beside Ohm's own baseline: it never
    /// shows among the lists, nor reaches the content rules or the engine
    /// filter.
    private const string LinkTrackingName = "link-tracking";
    internal static readonly Guid LinkTrackingId = new("d637b5d3-f321-4f63-98ce-9632840b1af8");
    public const string LinkTrackingUrl = FilterList.AdGuard + "17.txt";

    private static readonly TimeSpan ShortestRefresh = TimeSpan.FromHours(12);
    private static readonly TimeSpan LongestRefresh = TimeSpan.FromDays(7);
    private static readonly TimeSpan UsualRefresh = TimeSpan.FromDays(4);
    private static readonly TimeSpan FirstRetry = TimeSpan.FromMinutes(30);
    private static readonly TimeSpan LongestRetry = TimeSpan.FromHours(12);

    /// The first and the longest wait before a download the device never had
    /// is asked for again: what only a missing list names is not blocked, and
    /// without the resources no scriptlet runs.
    private static readonly TimeSpan FirstMissingRetry = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan MissingRetry = TimeSpan.FromMinutes(5);
    /// How long lists that arrived wait for the rest of their batch before
    /// they apply without it.
    private static readonly TimeSpan SettleLimit = TimeSpan.FromSeconds(3);
    /// The most times a failed download's retry wait doubles from the first.
    private const int MostRetryDoublings = 16;
    /// How much later than its refresh a copy is due at most, as a share of
    /// the refresh, so devices do not all ask at once.
    private const double RefreshSpread = 0.1;
    /// How long a download the core handed out keeps the list from being
    /// handed out again.
    private static readonly TimeSpan FetchLease = TimeSpan.FromMinutes(10);

    /// The `!#if` tokens that hold in WebKit's content rules: WebKit's own, and
    /// uBlock Origin's own syntax, which the engine reads.
    private static readonly string[] WebKitConditions = ["env_safari", "ext_ublock"];

    /// Ohm's own rules: third-party loads from well-known advertising and
    /// analytics hosts, which block before any list arrives and beside them,
    /// and video players that leave their place in the page to float over it
    /// as the reader scrolls on. YouTube holds a video back when its ads never
    /// play, so its player asks for videos as its previews do, and asks for the
    /// player's answer apart from the page's, whose stream the lists' own
    /// scriptlets would hold until it ends. A watch page brings the answer for
    /// its first video along, asked for with ads, so its player gets the
    /// video's ID and start alone and asks again: at once on the full site,
    /// which plays by itself, and as a video to tap on the phone one. A video
    /// that can't play, or was asked for without ads, keeps the page's answer.
    private const string BaselineRules = """
        ! Title: Ohm baseline
        ##.jw-flag-floating .jw-wrapper
        www.youtube.com##+js(ohm-youtube-player-request)
        www.youtube.com##+js(set, ytcfg.data_.EXPERIMENT_FLAGS.web_streaming_watch, false)
        www.youtube.com##+js(trusted-rpnt, script, '{raw_player_response:window.ytplayer.bootstrapPlayerResponse}', '(r=>location.pathname==="/watch"&&r?.playabilityStatus?.status==="OK"&&r.videoDetails?.videoId&&!/"yt_ad","value":"0"/.test(JSON.stringify(r.responseContext))?{video_id:r.videoDetails.videoId,start:r.playerConfig?.playbackStartConfig?.startSeconds}:{raw_player_response:r})(window.ytplayer.bootstrapPlayerResponse)')
        m.youtube.com##+js(ohm-youtube-player-request)
        m.youtube.com##+js(set, ytcfg.data_.EXPERIMENT_FLAGS.mweb_streaming_watch, false)
        m.youtube.com##+js(trusted-rpnt, script, '(function playerBootstrap()', '{const r=window.ytplayer.bootstrapPlayerResponse;if(location.pathname==="/watch"&&r?.playabilityStatus?.status==="OK"&&r.videoDetails?.videoId&&!/"yt_ad","value":"0"/.test(JSON.stringify(r.responseContext))){window.ytplayer.bootstrapPlayerResponse=void 0;queueMicrotask(()=>{window.ytplayer.bootstrapPlayerResponse=r;document.getElementById("movie_player")?.cueVideoByPlayerVars?.({video_id:r.videoDetails.videoId,start:r.playerConfig?.playbackStartConfig?.startSeconds})})}}(function playerBootstrap()')
        ||doubleclick.net^$third-party
        ||googleadservices.com^$third-party
        ||googlesyndication.com^$third-party
        ||google-analytics.com^$third-party
        ||googletagmanager.com^$third-party
        ||ads-twitter.com^$third-party
        ||analytics.twitter.com^$third-party
        ||scorecardresearch.com^$third-party
        ||quantserve.com^$third-party
        ||hotjar.com^$third-party
        ||segment.io^$third-party
        ||segment.com^$third-party
        ||mixpanel.com^$third-party
        ||amplitude.com^$third-party
        ||clarity.ms^$third-party
        ||nr-data.net^$third-party
        ||taboola.com^$third-party
        ||outbrain.com^$third-party
        ||snap.licdn.com^$third-party
        """;

    #endregion

    #region Variables

    private readonly Lock gate = new();
    /// Serializes rule-list announcements so an older publish never overtakes a
    /// newer one in the platform's state.
    private readonly Lock announceGate = new();
    private readonly string? folder;
    private readonly IReadOnlySet<string> conditions;
    private readonly IReadOnlySet<string> engineConditions;
    private readonly IReadOnlyList<string> languages;
    private readonly bool isMobile;
    /// Where the scriptlet and redirect resources come from, and the digest
    /// they must have.
    private readonly Download resourcesDownload;
    private readonly string resourcesDigest;
    private readonly Download linkTrackingDownload = new(LinkTrackingName, LinkTrackingId, LinkTrackingUrl);
    private readonly Func<FilterPreferences> preferences;
    private readonly Action<Change> announce;
    private readonly IClock clock;
    private readonly Dictionary<string, Copy> copies = [];
    /// How many times a copy's text was written or deleted, in total and per
    /// copy, so a compile tells a concurrent write of the same copy apart from
    /// an unrelated download or a file left stale on disk.
    private long copyWrites;
    private readonly Dictionary<string, long> copyWriteAt = [];
    /// Without a folder, keep the original UTF-8 bytes used for the digest
    /// and the compressed JSON WebKit needs only on a rule store miss.
    private readonly Dictionary<string, byte[]> heldTexts = [];
    private readonly Dictionary<string, (byte[] Compressed, int Characters)> heldSources = [];
    private readonly Dictionary<string, DateTimeOffset> leases = [];
    /// The link-tracking list's filters, with the digest of the copy they
    /// were read from, so each copy is read once, and how many times memory
    /// pressure let go of them, so a read under way then keeps nothing.
    private (string Digest, ParameterFilterList Filters)? linkTracking;
    private long linkTrackingReleases;
    private ContentRuleListSet published = new([]);
    private string? publishedKey;
    /// The set in force before the published one, whose rules the device
    /// keeps for a switch back.
    private (string Key, ContentRuleListSet Set)? previous;
    /// The rules being converted, and whether the inputs changed meanwhile.
    private string? buildingKey;
    private bool rebuildWanted;
    /// A list changed while other downloads were out: the lists convert once
    /// the last of them reports.
    private bool rebuildDeferred;
    /// The slot an engine that checks each request itself checks against,
    /// made when one first asks for it, and the compiled filter, which is in
    /// force in it and answers what a document hides on every engine.
    private ContentFilterSlot? slot;
    private ContentFilter? engine;
    /// How many readers use the engine outside the lock, and the engines a
    /// rebuild replaced while any did, freed once the last reader is done.
    private int engineReaders;
    private readonly List<ContentFilter> retiredEngines = [];
    private string? engineKey;
    /// Whether an engine or a page asked for the compiled filter: until then
    /// only the content rules follow the lists, so a launch that loads no page
    /// neither compiles nor holds it.
    private bool engineWanted;
    /// The compile under way, and whether the lists changed meanwhile.
    private string? buildingEngineKey;
    private bool engineRebuildWanted;
    /// The keys the lists in force compile to, with the pinned resources and
    /// without them, as the latest rebuild found them.
    private (string? Key, string? WithoutResources) wantedEngine;
    /// Held while a rebuild decides, and loads back a saved filter, so an ask
    /// that finds a load under way waits for it rather than finding no filter.
    private readonly Lock engineLoadGate = new();
    private bool engineLoading;
    /// When an ask compiles the filter again after a compile that left none in
    /// force, or null while one is or none failed.
    private DateTimeOffset? engineRetryAt;
    /// The workers converting the rules or compiling the engine filter that
    /// may still run, including one a newer worker replaced while it
    /// announced its rules; whether the library stopped, after which none
    /// starts; and whether it closed, after which nothing writes in the folder.
    private readonly List<Task> workers = [];
    private bool stopped;
    private bool closed;

    #endregion

    #region Constructors

    /// The library for a core keeping its session in `storageDirectory`, or in
    /// memory without one. `languages` decide the regional lists that are on
    /// by default; `preferences` answers the person's own choices, the lists
    /// they added and their own filters. Tests may name resources of their own
    /// with their digest, `resourcesDigest`.
    public FilterLibrary(string? storageDirectory, DevicePlatform platform, IReadOnlyList<string>? languages,
        Func<FilterPreferences> preferences, Action<Change> announce, IClock clock, string? resourcesUrl = null,
        string? resourcesDigest = null) {
        ArgumentNullException.ThrowIfNull(platform);
        ArgumentNullException.ThrowIfNull(preferences);
        ArgumentNullException.ThrowIfNull(announce);
        ArgumentNullException.ThrowIfNull(clock);
        folder = storageDirectory is null ? null : Path.Combine(storageDirectory, "ContentFilter");
        conditions = new HashSet<string>([.. WebKitConditions, .. platform.FilterConditions]);
        engineConditions = new HashSet<string>([.. platform.EngineConditions, .. platform.FilterConditions]);
        this.languages = languages ?? [];
        isMobile = platform == DevicePlatform.Mobile;
        this.preferences = preferences;
        resourcesDownload = new(ResourcesName, ResourcesId, resourcesUrl ?? PublishedResourcesUrl);
        this.resourcesDigest = resourcesDigest ?? ResourcesSHA256;
        this.announce = announce;
        this.clock = clock;
        RestoreState();
    }

    #endregion

    #region Actions - Lists

    /// Whether `list` is on until the person chooses.
    public bool StartsOn(FilterList list) => list.IsOnByDefault(languages, isMobile);

    /// Whether the device subscribes to `list`: as the person turned it, or as
    /// it starts.
    private bool IsOn(FilterList list, FilterPreferences chosen) =>
        chosen.Choices.TryGetValue(list, out bool isOn) ? isOn : StartsOn(list);

    /// What the switch for `kind` turns each of its lists to: the recommended
    /// ones on and the others off, or all of them off.
    public IEnumerable<(FilterList List, bool IsOn)> Switched(ContentBlockKind kind, bool isOn) =>
        kind.Lists.Select(list => (list, isOn && list.IsRecommendedOn(isMobile)));

    /// How a catalog list is named on the wire: the same on every device.
    internal static Guid IdOf(FilterList list) =>
        new(SHA256.HashData(Encoding.UTF8.GetBytes("ohm.filter-list:" + list.Name)).AsSpan(0, 16));

    /// How a list the person added is named on the device.
    private static string NameOf(CustomFilterList list) => NameOf(list.Id);

    private static string NameOf(Guid id) => AddedPrefix + id.ToString("N");

    private static string HostOf(string url) => Uri.TryCreate(url, UriKind.Absolute, out var address) ? address.Host : url;

    private static string Digest(ReadOnlySpan<byte> bytes) => Convert.ToHexStringLower(SHA256.HashData(bytes));

    private static string Digest(string text) => Digest(Encoding.UTF8.GetBytes(text));

    private static string FilterKey(string prefix, IReadOnlySet<string> activeConditions, IReadOnlyList<Input> inputs) {
        var description = new StringBuilder(prefix).Append(':').Append(BaselineDigest).Append('\n');
        description.AppendJoin(',', activeConditions.Order(StringComparer.Ordinal)).Append('\n');
        foreach (var input in inputs) description.Append(input).Append('\n');
        return Digest(description.ToString());
    }

    /// The lists the device subscribes to: the catalog's, then the person's.
    private IEnumerable<Download> Lists(FilterPreferences chosen) =>
        FilterList.All.Where(list => IsOn(list, chosen)).Select(list => new Download(list.Name, IdOf(list), list.Source, list.Mirror))
            .Concat(chosen.CustomLists.Where(list => list.IsOn).Select(list => new Download(NameOf(list), list.Id, list.Url)));

    /// Every download in force: the lists the device subscribes to, the
    /// resources, and the link-tracking list while the device cleans copied
    /// links.
    private IEnumerable<Download> Downloads(FilterPreferences chosen) {
        var downloads = Lists(chosen).Where(list => list.Url is not null).Append(resourcesDownload);
        return chosen.CleansCopiedLinks ? downloads.Append(linkTrackingDownload) : downloads;
    }

    /// The websites the list `id` applies on.
    private static FilterListScope ScopeOf(Guid id, FilterPreferences chosen) =>
        chosen.Scopes.GetValueOrDefault(id) ?? FilterListScope.Everywhere;

    /// Ad blocking as the settings show it. Everything but the person's own
    /// choices is derived here from the lists that are on and their copies.
    public FilterLists States() {
        var chosen = preferences();
        lock (gate) {
            var catalog = FilterList.All.Select(list => {
                var copy = copies.GetValueOrDefault(list.Name);
                return new FilterListState(list, IdOf(list), IsOn(list, chosen), copy?.Health ?? FilterListHealth.Waiting,
                    copy?.UpdatedAt, !chosen.HeldLists.Contains(IdOf(list)), ScopeOf(IdOf(list), chosen));
            }).ToList();
            var custom = chosen.CustomLists.Select(list => {
                var copy = copies.GetValueOrDefault(NameOf(list));
                // The text of one added without an address is nowhere else, so losing it is a failure.
                var missing = list.Url is null ? FilterListHealth.Failing : FilterListHealth.Waiting;
                return new CustomFilterListState(list, list.Name ?? copy?.Title ?? (list.Url is { } url ? HostOf(url) : "Filter list"),
                    copy?.Health ?? missing, copy?.UpdatedAt, !chosen.HeldLists.Contains(list.Id), ScopeOf(list.Id, chosen));
            });
            var on = catalog.Where(state => state.IsOn).Select(state => state.List).ToHashSet();
            var kinds = ContentBlockKind.Switches.Select(kind => new FilterKindState(kind, kind.Lists.Any(on.Contains),
                kind.Lists.Any(on.Contains) && Switched(kind, isOn: true).Any(choice => on.Contains(choice.List) != choice.IsOn)));
            bool isCustomized = catalog.Any(state => state.IsOn != StartsOn(state.List) || !state.UpdatesItself || state.Scope != FilterListScope.Everywhere);
            return new(chosen.BlocksContent, isCustomized, [.. kinds], catalog,
                [.. custom], chosen.CustomFilters, chosen.Schedule);
        }
    }

    /// The copy of the list `id` names, a catalog one or one the person added,
    /// with where it comes from: what its header says, and its size.
    public FilterListDetails Details(Guid id) {
        var text = Text(id);
        var header = new FilterListText(text ?? "");
        string? address = FilterList.All.FirstOrDefault(list => IdOf(list) == id)?.Source
            ?? preferences().CustomLists.FirstOrDefault(list => list.Id == id)?.Url;
        return new(address, header.Homepage(), header.Version(), header.License(),
            text is null ? null : header.RuleCount(), text is null ? null : Encoding.UTF8.GetByteCount(text));
    }

    /// The rules of the list `id` names as the device holds them, or null for
    /// a list it holds no copy of.
    public string? Text(Guid id) {
        string name = FilterList.All.FirstOrDefault(list => IdOf(list) == id)?.Name ?? NameOf(id);
        byte[]? held;
        lock (gate) {
            if (!copies.TryGetValue(name, out var copy) || copy.Digest is null) return null;
            held = heldTexts.GetValueOrDefault(name);
        }
        if (folder is null) return held is null ? null : Encoding.UTF8.GetString(held);
        try {
            return File.ReadAllText(Path.Combine(folder, "lists", name + ".txt"));
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            return null;
        }
    }

    /// What tells the text of the list the person added as `id` from another,
    /// and what the list is titled, or null for one whose text is gone.
    public (string Mark, string? Title)? Kept(Guid id) {
        lock (gate) return copies.GetValueOrDefault(NameOf(id)) is { Digest: { } digest } copy ? (digest, copy.Title) : null;
    }

    /// The downloads due now: each one in force whose copy is missing or due,
    /// unless one was handed out moments ago. Handing them out keeps them
    /// from being handed out again for a while.
    public IReadOnlyList<FilterDownload> Due() => Due(native: false);

    private IReadOnlyList<FilterDownload> Due(bool native) {
        if (nativeDownloads != native) return [];
        var chosen = preferences();
        var now = clock.Now;
        lock (gate) {
            var due = new List<FilterDownload>();
            foreach (var source in Downloads(chosen)) {
                copies.TryGetValue(source.Name, out var copy);
                // Resources other than the pinned ones, as an earlier release
                // pinned, are replaced at once.
                bool stale = source == resourcesDownload && copy?.Digest is { } held && held != resourcesDigest
                    && copy.Failures == 0;
                // Do not send validators for a catalog copy the interface could have written.
                bool needsNative = native && IsCatalog(source) && copy is { Native: false, Digest: not null };
                // A long wait that failures left never applies to a download the device lacks.
                bool missing = copy is { Digest: null, TooLarge: false } && copy.DueAt - now > MissingRetry;
                if (copy is not null && copy.DueAt > now && !stale && !missing && !(needsNative && copy.Failures == 0)) continue;
                if (leases.TryGetValue(source.Name, out var leased) && now - leased < FetchLease) continue;
                leases[source.Name] = now;
                string address = source.Address(copy)!;
                bool holdsText = copy?.Digest is not null && !stale && !needsNative && address == source.Url;
                due.Add(new(source.Id, address, holdsText ? copy!.EntityTag : null, holdsText ? copy!.LastModified : null));
            }
            return due;
        }
    }

    /// Makes every download in force due now, as the person asked to update
    /// the lists, so the platform downloads each again on its next ask.
    /// Answers whether any was held.
    public bool RefreshAll() {
        var chosen = preferences();
        var now = clock.Now;
        lock (gate) {
            bool any = false;
            foreach (var source in Downloads(chosen)) {
                leases.Remove(source.Name);
                if (!copies.TryGetValue(source.Name, out var copy) || copy.DueAt <= now) continue;
                copies[source.Name] = copy with { DueAt = now };
                any = true;
            }
            if (any) SaveState();
            return any;
        }
    }

    /// What `id` names among the downloads in force, or null for one the
    /// person turned off or removed since it was handed out.
    private Download? DownloadOf(Guid id, string? nativeAddress) {
        if (nativeDownloads != (nativeAddress is not null)) return null;
        // A custom list ID can coincide with a catalog ID. Only the address
        // the updater actually used can credit the catalog copy.
        return Downloads(preferences()).FirstOrDefault(source => source.Id == id
            && (nativeAddress is null || source.Url == nativeAddress || source.Mirror == nativeAddress));
    }

    private static bool IsCatalog(Download source) => FilterList.Named(source.Name) is not null;

    /// Keeps the copy a download of `id` brought, due again when the list says
    /// it expires, and converts the lists again if its rules changed. Answers
    /// whether `id` names a download the core asked for. The caller holds no
    /// core lock: the text is hashed, counted and written here.
    public bool Fetched(Guid id, string text, string? entityTag, string? lastModified, string? nativeAddress = null) {
        ArgumentNullException.ThrowIfNull(text);
        if (DownloadOf(id, nativeAddress) is not { } source) return false;
        var bytes = Encoding.UTF8.GetBytes(text);
        string digest = Digest(bytes);
        // Resources run in pages, so only the pinned bytes are kept.
        if (source == resourcesDownload && digest != resourcesDigest) {
            Fail(source, tooLarge: false);
            return true;
        }
        // A page served in a list's place, as by a network that wants a sign-in.
        if (source != resourcesDownload && !IsList(text)) {
            Fail(source, tooLarge: false);
            return true;
        }
        var listText = new FilterListText(text);
        if (bytes.Length > MaximumListBytes || listText.RuleCount() > MaximumListRules) {
            Fail(source, tooLarge: true);
            return true;
        }
        var refresh = Refresh(listText.Expiry());
        var now = clock.Now;
        bool changed;
        lock (gate) {
            bool fromNative = nativeAddress is not null && IsCatalog(source);
            changed = !copies.TryGetValue(source.Name, out var previous) || previous.Digest != digest
                || previous.Native != fromNative;
            if (changed) {
                WriteText(source.Name, bytes);
                RecordCopyWrite(source.Name);
            }
            // What the mirror says of its copy means nothing to the source.
            bool mirrored = source.Address(previous) != source.Url;
            copies[source.Name] = new(digest, mirrored ? null : entityTag, mirrored ? null : lastModified, now, Next(source, now, refresh),
                refresh, 0, listText.Title(), Native: fromNative);
            leases.Remove(source.Name);
            SaveState();
        }
        // The link-tracking list has no content rules to convert.
        RebuildWhenSettled(changed && source != linkTrackingDownload);
        return true;
    }

    /// Whether `text` could be a filter list: a web page or a program in a
    /// list's place starts as no rule does.
    private static bool IsList(string text) => text.AsSpan().TrimStart() is [not ('<' or '{'), ..];

    /// Throws `Rejected` unless `text` is a filter list the core can use.
    public static void RequireUsable(string text) {
        ArgumentNullException.ThrowIfNull(text);
        int rules = new FilterListText(text).RuleCount();
        if (rules == 0 || !IsList(text)) throw new Rejected(new FilterListTextInvalid());
        if (rules > MaximumListRules || Encoding.UTF8.GetByteCount(text) > MaximumListBytes) throw new Rejected(new FilterListTextTooLarge());
    }

    /// Keeps `text` as the copy of the list the person added as `id`, titled
    /// `name`, or as it was before without one, unless it names itself.
    public void Keep(Guid id, string name, string text) {
        var bytes = Encoding.UTF8.GetBytes(text);
        string key = NameOf(id);
        var now = clock.Now;
        lock (gate) {
            WriteText(key, bytes);
            RecordCopyWrite(key);
            copies[key] = new(Digest(bytes), null, null, now, DateTimeOffset.MaxValue, UsualRefresh, 0,
                new FilterListText(text).Title() ?? (name.Length > 0 ? name : copies.GetValueOrDefault(key)?.Title));
            SaveState();
        }
    }

    /// The copy `id` names is still current, as its server said. Answers
    /// whether the device holds that copy.
    public bool NotModified(Guid id, string? nativeAddress = null) {
        if (DownloadOf(id, nativeAddress) is not { } source) return false;
        var now = clock.Now;
        lock (gate) {
            if (!copies.TryGetValue(source.Name, out var copy) || copy.Digest is null
                || (nativeAddress is not null && IsCatalog(source) && !copy.Native)) return false;
            copies[source.Name] = copy with { UpdatedAt = now, DueAt = Next(source, now, copy.Refresh), Failures = 0 };
            leases.Remove(source.Name);
            SaveState();
        }
        RebuildWhenSettled(false);
        return true;
    }

    /// A download of `id` failed: the copy the device holds stays in use, and
    /// it is tried again later, each time a little later than the last.
    /// Answers whether `id` names a download the core asked for.
    public bool Failed(Guid id, string? nativeAddress = null) {
        if (DownloadOf(id, nativeAddress) is not { } source) return false;
        Fail(source, tooLarge: false);
        return true;
    }

    /// A download of `id` grew past the most the core keeps, and the platform
    /// stopped it: the copy the device holds stays in use, and the list shows
    /// it is too large. Answers whether `id` names a download the core asked for.
    public bool TooLarge(Guid id, string? nativeAddress = null) {
        if (DownloadOf(id, nativeAddress) is not { } source) return false;
        Fail(source, tooLarge: true);
        return true;
    }

    /// Keeps the copy the device holds after a download of `source` brought
    /// nothing it can use, too large or not at all, and tries again later.
    private void Fail(Download source, bool tooLarge) {
        var now = clock.Now;
        lock (gate) {
            var copy = copies.GetValueOrDefault(source.Name) ?? new(null, null, null, null, now, UsualRefresh, 0);
            int failures = copy.Failures + 1;
            tooLarge |= copy.TooLarge;
            var (first, longest) = copy.Digest is null && !tooLarge ? (FirstMissingRetry, MissingRetry) : (FirstRetry, LongestRetry);
            // Its mirror is asked at once, before the wait.
            bool asksMirror = source.Mirror is not null && failures % 2 == 1;
            int waits = source.Mirror is null ? failures : failures / 2;
            var retry = asksMirror ? TimeSpan.Zero
                : TimeSpan.FromTicks(Math.Min(longest.Ticks, first.Ticks << Math.Min(waits - 1, MostRetryDoublings)));
            copies[source.Name] = copy with { DueAt = now + retry, Failures = failures, TooLarge = tooLarge };
            leases.Remove(source.Name);
            SaveState();
        }
        RebuildWhenSettled(false);
    }

    /// Applies a filter-preference change `mutate` serialized with engine and
    /// protected-scriptlet preference snapshots, so no compiling worker reads a
    /// stale choice while installing or pruning, and rebuilds when it changed.
    public bool ApplySubscriptionChange(Func<bool> mutate) {
        ArgumentNullException.ThrowIfNull(mutate);
        bool changed;
        lock (engineLoadGate) {
            lock (protectedLoadGate) {
                changed = mutate();
            }
        }
        if (changed) SubscriptionsChanged();
        return changed;
    }

    /// The person turned a list on or off, added or removed one, or changed
    /// their own filters. A list they removed goes with its copy.
    public void SubscriptionsChanged() {
        var kept = preferences().CustomLists.Select(NameOf).ToHashSet();
        lock (gate) {
            List<string>? removed = null;
            foreach (var name in copies.Keys)
                if (IsAdded(name) && !kept.Contains(name))
                    (removed ??= []).Add(name);
            if (removed is not null) {
                foreach (var gone in removed) {
                    copies.Remove(gone);
                    leases.Remove(gone);
                    heldTexts.Remove(gone);
                    RecordCopyWrite(gone);
                    if (folder is not null && !closed) File.Delete(Path.Combine(folder, "lists", gone + ".txt"));
                }
            }
            SaveState();
        }
        Rebuild();
    }

    /// Converts the lists again once no download handed out moments ago is
    /// still to report, so a batch of downloads converts them once, or after
    /// `SettleLimit`, so a slow one never holds back the others; `changed` says
    /// this report changed a list.
    private void RebuildWhenSettled(bool changed) {
        var now = clock.Now;
        lock (gate) {
            if (changed && !rebuildDeferred) {
                rebuildDeferred = true;
                _ = Task.Delay(SettleLimit).ContinueWith(_ => RebuildDeferred(), TaskScheduler.Default);
            }
            // The link-tracking list feeds no rules, so a download of it in
            // flight holds no rebuild back.
            if (!rebuildDeferred || leases.Any(lease => lease.Key != LinkTrackingName && now - lease.Value < FetchLease)) return;
        }
        RebuildDeferred();
    }

    private void RebuildDeferred() {
        lock (gate) {
            if (!rebuildDeferred) return;
            rebuildDeferred = false;
        }
        Rebuild();
    }

    /// How long a copy stays current: what the list says, within the bounds
    /// that keep updates neither stale nor a burden on its maintainers.
    private static TimeSpan Refresh(TimeSpan? expiry) {
        var refresh = expiry ?? UsualRefresh;
        return refresh < ShortestRefresh ? ShortestRefresh : refresh > LongestRefresh ? LongestRefresh : refresh;
    }

    /// When the copy of `source` brought up to date `now` is due: after what
    /// the person's schedule says, or its list's own `refresh`, spread over
    /// `RefreshSpread` of it, and never for a list that stays as it is. What
    /// keeps Ohm itself working follows no schedule.
    private DateTimeOffset Next(Download source, DateTimeOffset now, TimeSpan refresh) {
        var chosen = preferences();
        bool isList = source != resourcesDownload && source != linkTrackingDownload;
        var interval = isList ? chosen.Schedule.Interval ?? refresh : refresh;
        if (interval == TimeSpan.MaxValue || (isList && chosen.HeldLists.Contains(source.Id))) return DateTimeOffset.MaxValue;
        return now + interval + TimeSpan.FromTicks((long)(interval.Ticks * RefreshSpread * Random.Shared.NextDouble()));
    }

    /// Makes every current copy due as the person's schedule now says.
    public void Reschedule() {
        lock (gate) {
            foreach (var source in Downloads(preferences()))
                if (copies.GetValueOrDefault(source.Name) is { Digest: not null, Failures: 0, UpdatedAt: { } updated } copy)
                    copies[source.Name] = copy with { DueAt = Next(source, updated, copy.Refresh) };
            SaveState();
        }
    }

    #endregion

    #region Actions - Link tracking

    /// The `$removeparam` filters of the link-tracking list's latest copy,
    /// read once per copy, or null before one arrived. The first ask after a
    /// copy arrives reads it holding no lock.
    public ParameterFilterList? LinkTrackingFilters() {
        string digest;
        long releases, writes;
        lock (gate) {
            if (copies.GetValueOrDefault(LinkTrackingName)?.Digest is not { } held) return null;
            if (linkTracking is { } read && read.Digest == held) return read.Filters;
            digest = held;
            releases = linkTrackingReleases;
            writes = copyWrites;
        }
        if (VerifiedText(LinkTrackingName, digest, writes) is not { } text) return null;
        var filters = ParameterFilterList.Read(new FilterListText(text).Resolved(engineConditions));
        // A copy that arrived meanwhile is read on the next ask, and filters
        // memory pressure let go of meanwhile are not kept.
        lock (gate) {
            if (linkTrackingReleases == releases && copies.GetValueOrDefault(LinkTrackingName)?.Digest == digest)
                linkTracking = (digest, filters);
        }
        return filters;
    }

    #endregion

    #region Actions - Memory pressure

    /// Gives back what the filters keep beyond what blocking needs, as the
    /// system asks at `level`: on a warning, the pages' resources the filters
    /// remember and the link-tracking filters read from their copy; on a
    /// critical ask, also the compiled filter itself, unless an engine checks
    /// each request against the slot. It loads back from the copy its compile
    /// saved on the next ask, without compiling. The protected pages' filter
    /// has no such copy, so it stays for their next ask.
    public void RelieveMemoryPressure(MemoryPressureLevel level) {
        ArgumentNullException.ThrowIfNull(level);
        bool critical = level == MemoryPressureLevel.Critical;
        lock (gate) {
            engine?.ClearCaches();
            protectedScriptlets?.ClearCaches();
            linkTracking = null;
            linkTrackingReleases++;
            if (critical) {
                // A slot's engine checks every request against the filter,
                // which must stay; without one, only pages ask, and the
                // next ask loads it back unless a replacement is compiling,
                // handing off, or needed because the active filter does not
                // match the wanted lists.
                if (slot is null && (engine is null
                    || (buildingEngineKey is null && !engineRebuildWanted && !engineLoading && engineKey == wantedEngine.Key))) {
                    Retire(engine);
                    engine = null;
                    engineKey = null;
                    engineWanted = false;
                    engineRebuildWanted = false;
                }
            }
        }
        if (critical) ManagedHeap.CompactSoon();
    }

    #endregion

    #region Actions - Lifetime

    /// Starts no worker from now on, waits for every one still converting,
    /// compiling or announcing so they keep and announce what they made, and
    /// then closes: a download reported or a list changed afterwards writes
    /// nothing, so once this returns no worker runs and nothing writes in the
    /// folder. A worker that failed stays unreported, as it was while the
    /// library ran.
    public void Stop() {
        Task[] running;
        // Take `engineLoadGate` first, the same order as `BuildEngine`, so
        // stopping never lands between its save guard and its install guard.
        lock (engineLoadGate) {
            lock (gate) {
                stopped = true;
                running = [.. workers];
            }
        }
        Task.WhenAll(running).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing).GetAwaiter().GetResult();
        lock (gate) closed = true;
    }

    /// Records a write, removal or discard of `name`'s copy. The caller holds
    /// the lock.
    private void RecordCopyWrite(string name) => copyWriteAt[name] = ++copyWrites;

    /// Runs `work` on a worker that `Stop` waits for, forgetting those that
    /// finished, and collects once it is done. The caller holds the lock.
    private Task StartWorker(Action work) {
        workers.RemoveAll(worker => worker.IsCompleted);
        var worker = Task.Run(() => {
            try {
                work();
            } finally {
                ManagedHeap.CollectSoon();
            }
        });
        workers.Add(worker);
        return worker;
    }

    #endregion
}
