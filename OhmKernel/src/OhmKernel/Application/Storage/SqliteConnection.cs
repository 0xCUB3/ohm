using System.Collections.Immutable;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// One connection to a session file and its `checkpoint(part, data)` table.
/// Not thread-safe: its owner serializes every call.
internal sealed partial class SqliteConnection : IDisposable {
    #region Static Variables

    /// A part is never empty and never larger than a session input may be.
    public const int MaximumPartBytes = NativeSessionAuthority.MaximumBytes;

    private const int BusyTimeoutMilliseconds = 2000;

    #endregion

    #region Variables

    private nint handle;

    #endregion

    #region Constructors

    private SqliteConnection(nint handle) => this.handle = handle;

    /// Opens `source` with SQLite's `flags`; a URI source needs `Sqlite.OpenUri`.
    public static SqliteConnection Open(string source, int flags) {
        int result = Sqlite.sqlite3_open_v2(source, out var handle, flags | Sqlite.OpenFullMutex, null);
        if (result != Sqlite.Ok) {
            string message = handle != 0 ? Sqlite.Message(handle) : "";
            if (handle != 0) Sqlite.sqlite3_close_v2(handle);
            throw new StorageException(SqliteFailure.ReasonFor(result), $"Cannot open {source}: {message} ({result})");
        }
        var connection = new SqliteConnection(handle);
        Sqlite.sqlite3_busy_timeout(handle, BusyTimeoutMilliseconds);
        return connection;
    }

    #endregion

    #region Actions - Statements

    public void Execute(string sql) {
        int result = Sqlite.sqlite3_exec(handle, sql, 0, 0, 0);
        if (result != Sqlite.Ok) throw Failure(result);
    }

    /// Runs `body` inside `BEGIN IMMEDIATE … COMMIT`; any failure rolls back.
    public void InTransaction(Action body) {
        Execute("BEGIN IMMEDIATE");
        try {
            body();
            Execute("COMMIT");
        } catch {
            try { Execute("ROLLBACK"); } catch (StorageException) { }
            throw;
        }
    }

    /// The storage version the file records in `PRAGMA user_version`.
    public int ReadUserVersion() => Query("PRAGMA user_version", statement => {
        if (Sqlite.sqlite3_step(statement) != Sqlite.Row) throw Failure(Sqlite.sqlite3_extended_errcode(handle));
        return Sqlite.sqlite3_column_int(statement, 0);
    });

    private T Query<T>(string sql, Func<nint, T> body) {
        int prepared = Sqlite.sqlite3_prepare_v2(handle, sql, -1, out var statement, 0);
        if (prepared != Sqlite.Ok) throw Failure(prepared);
        try { return body(statement); } finally { Sqlite.sqlite3_finalize(statement); }
    }

    private StorageException Failure(int result) =>
        new(SqliteFailure.ReasonFor(result), $"{Sqlite.Message(handle)} ({result})");

    #endregion

    #region Actions - Parts

    /// A part's bytes, or null when the table does not hold it.
    public byte[]? Read(string part) => Query("SELECT data FROM checkpoint WHERE part=?", statement => {
        Bind(statement, part);
        int result = Sqlite.sqlite3_step(statement);
        if (result == Sqlite.Done) return null;
        if (result != Sqlite.Row) throw Failure(result);
        var data = Sqlite.ColumnBlob(statement, 0);
        return data.Length is > 0 and <= MaximumPartBytes
            ? data : throw new StorageException(StorageFailure.Damaged, $"The stored part {part} is empty or too large.");
    });

    /// Every part the table holds.
    public IReadOnlyList<string> Parts() => Query("SELECT part FROM checkpoint", statement => {
        var parts = new List<string>();
        while (true) {
            int result = Sqlite.sqlite3_step(statement);
            if (result == Sqlite.Done) return parts;
            if (result != Sqlite.Row) throw Failure(result);
            parts.Add(Sqlite.ColumnText(statement, 0));
        }
    });

    public void Write(string part, byte[] data) {
        if (data.Length is 0 or > MaximumPartBytes)
            throw new StorageException(StorageFailure.Unavailable, $"The part {part} is empty or too large to store.");
        Query("INSERT INTO checkpoint(part,data) VALUES(?,?) ON CONFLICT(part) DO UPDATE SET data=excluded.data", statement => {
            Bind(statement, part);
            int bound = Sqlite.BindBlob(statement, 2, data);
            if (bound != Sqlite.Ok) throw Failure(bound);
            int result = Sqlite.sqlite3_step(statement);
            return result == Sqlite.Done ? result : throw Failure(result);
        });
    }

    public void Remove(string part) => Query("DELETE FROM checkpoint WHERE part=?", statement => {
        Bind(statement, part);
        int result = Sqlite.sqlite3_step(statement);
        return result == Sqlite.Done ? result : throw Failure(result);
    });

    private void Bind(nint statement, string part) => Bind(statement, 1, part);

    #endregion

    #region Actions - Device store

    /// Creates the device store's tables beside the checkpoint table: each
    /// part's, and the cloud transport's. They are additive: a build that
    /// predates them reads the file as before.
    public void CreateDeviceTables() {
        foreach (string table in DevicePart.All.SelectMany(part => part.Tables)) Execute(table);
        Execute("CREATE TABLE IF NOT EXISTS device_cloud_transport (id INTEGER PRIMARY KEY CHECK (id = 0), "
            + "record_schema INTEGER NOT NULL, requires_full_pull INTEGER NOT NULL, awaits_account_decision INTEGER NOT NULL, "
            + "overwrites_cloud INTEGER NOT NULL, engine_state BLOB)");
        Execute("CREATE TABLE IF NOT EXISTS device_cloud_record (name TEXT PRIMARY KEY, fields BLOB NOT NULL, schema_version INTEGER)");
    }

    /// Everything the device store holds. A row whose identities or names do
    /// not read is left out.
    public DeviceRecords ReadDevice() => new(ReadWindows(), ReadReopening(), ReadSitePermissions(), ReadSiteEngines(), ReadShortcuts(),
        ReadLinks(), ReadSetupDraft(), ReadSetupCompleted(), ReadAdoptions(), ReadTabGroups(), ReadDefaultEngine()) {
        PaletteMemories = ReadPaletteMemories(),
        SearchCatalog = ReadSearchCatalog(),
        ReopeningPages = ReadReopeningPages(),
        LaunchedRelease = ReadLaunchedRelease(),
        BlocksContent = ReadBlocksContent(),
        FilterSchedule = ReadFilterSchedule(),
        HeldFilterLists = ReadHeldFilterLists(),
        FilterListScopes = ReadFilterListScopes(),
        FilterListChoices = ReadFilterListChoices(),
        BlockingSites = ReadBlockingSites(),
        CustomFilterLists = ReadCustomFilterLists(),
        CustomFilters = ReadCustomFilters(),
        Pages = ReadPages(),
        Downloads = ReadDownloads(),
        SyncsWithICloud = ReadSyncsWithICloud(),
        SiteControlTopActions = ReadSiteControlTopActions(),
        SiteZoom = ReadSiteZoom(),
        PrivacyReport = ReadPrivacyReport(),
        Extensions = ReadExtensions(),
        Appearance = ReadAppearance(),
        SettingsLedger = ReadSettingsLedger(),
        SyncPartsOff = ReadNotes(OffNote).Select(SyncPart.Named).OfType<SyncPart>().ToHashSet()
    };

    /// How the notes about sync are told apart: a part kept off, a piece of
    /// text iCloud holds, and an area that said what it has.
    private const string OffNote = "off", SentNote = "sent", BegunNote = "begun";

    private SettingsLedger ReadSettingsLedger() {
        var settings = ImmutableDictionary.CreateBuilder<Guid, KeptSetting>();
        Rows("SELECT id, document FROM device_synced_setting", statement => {
            if (Guid.TryParse(Sqlite.ColumnText(statement, 0), out var id) && KeptSetting.Decoded(Sqlite.ColumnText(statement, 1)) is { } kept)
                settings[id] = kept;
        });
        return new(settings.ToImmutable(), [.. ReadNotes(SentNote).Select(Guid.Parse)], [.. ReadNotes(BegunNote)]);
    }

    private List<string> ReadNotes(string kind) {
        var notes = new List<string>();
        Rows("SELECT kind, value FROM device_sync_note", statement => {
            if (Sqlite.ColumnText(statement, 0) == kind) notes.Add(Sqlite.ColumnText(statement, 1));
        });
        return notes;
    }

    /// How Ohm looks on this device, or as a device starts until the store
    /// keeps it.
    private DeviceAppearance ReadAppearance() => DeviceAppearanceDocument.Read(KeptAppearance());

    /// The appearance document the store holds, or null before it holds one.
    private string? KeptAppearance() {
        string? document = null;
        Rows("SELECT document FROM device_appearance", statement => document = Sqlite.ColumnText(statement, 0));
        return document;
    }

    /// How this device shows pages, or the defaults until the store keeps
    /// them. A background activity this build does not know keeps its
    /// default.
    private PagePreferences ReadPages() {
        var pages = PagePreferences.Default;
        Rows("SELECT default_zoom, background_activity, high_frame_rate FROM device_pages", statement =>
            pages = new(PagePreferences.Bounded(Sqlite.sqlite3_column_double(statement, 0)),
                BackgroundPageActivity.Named(Sqlite.ColumnText(statement, 1)) ?? PagePreferences.Default.BackgroundActivity,
                Sqlite.sqlite3_column_int(statement, 2) != 0));
        return pages;
    }

    /// Where each Space's downloads go, in the order they were chosen. A row
    /// whose Space does not read is left out.
    private List<SpaceDownloadPreferences> ReadDownloads() {
        var downloads = new List<SpaceDownloadPreferences>();
        Rows("SELECT space, asks, folder_name, folder_token FROM device_space_download ORDER BY position", statement => {
            if (Identity(statement, 0) is not { } space) return;
            var folder = Sqlite.ColumnIsNull(statement, 2) || Sqlite.ColumnIsNull(statement, 3)
                ? null
                : new DownloadFolder(Sqlite.ColumnText(statement, 2), Sqlite.ColumnBlob(statement, 3));
            downloads.Add(new(space, Sqlite.sqlite3_column_int(statement, 1) != 0, folder));
        });
        return downloads;
    }

    /// Whether this device syncs with iCloud: it does, until the store says
    /// otherwise.
    private bool ReadSyncsWithICloud() {
        bool syncs = true;
        Rows("SELECT enabled FROM device_cloud_sync", statement => syncs = Sqlite.sqlite3_column_int(statement, 0) != 0);
        return syncs;
    }

    /// The actions the person keeps on top of Site Controls, first to last.
    /// An action this build does not know is left out, and its slot goes to a
    /// default when the device restores them.
    private List<SiteControlAction> ReadSiteControlTopActions() {
        var actions = new List<SiteControlAction>();
        Rows("SELECT action FROM device_site_control_action ORDER BY slot", statement => {
            if (SiteControlAction.Named(Sqlite.ColumnText(statement, 0)) is { } action) actions.Add(action);
        });
        return actions;
    }

    /// Whether Ohm blocks, or null when the store does not say. It keeps the
    /// name of the level earlier builds blocked at, so they read it too.
    private bool? ReadBlocksContent() => ReadLevel() is { } level ? level != OffLevel : null;

    private string? ReadLevel() {
        string? level = null;
        Rows("SELECT level FROM device_content_blocking", statement => level = Sqlite.ColumnText(statement, 0));
        return level is OffLevel or OnLevel or StrictLevel ? level : null;
    }

    private const string OffLevel = "off", OnLevel = "balanced", StrictLevel = "strict";
    /// What earlier builds called AdGuard's annoyance lists as one.
    private const string AdGuardAnnoyances = "adguard-annoyances";
    private static readonly FilterList[] AdGuardAnnoyanceLists =
        [FilterList.AdGuardPopups, FilterList.AdGuardWidgets, FilterList.AdGuardOtherAnnoyances];

    /// The lists that differ from what they start as. A list this build does
    /// not know is left out; the Strict level of earlier builds, and a list
    /// that others replaced, read as the lists they turned on.
    private Dictionary<FilterList, bool> ReadFilterListChoices() {
        var choices = new Dictionary<FilterList, bool>();
        void TurnOn(params IEnumerable<FilterList> lists) {
            foreach (var list in lists) choices.TryAdd(list, true);
        }
        bool? annoyances = null;
        Rows("SELECT name, is_on FROM device_filter_list", statement => {
            string name = Sqlite.ColumnText(statement, 0);
            bool isOn = Sqlite.sqlite3_column_int(statement, 1) != 0;
            if (FilterList.Named(name) is { } list) choices[list] = isOn;
            else if (name == AdGuardAnnoyances) annoyances = isOn;
        });
        bool strict = ReadLevel() == StrictLevel;
        if (strict) TurnOn(FilterList.AdGuardBase, FilterList.EasyListCookie);
        if (annoyances ?? strict) TurnOn(AdGuardAnnoyanceLists);
        return choices;
    }

    private FilterUpdateSchedule ReadFilterSchedule() {
        FilterUpdateSchedule? schedule = null;
        Rows("SELECT schedule FROM device_filter_schedule", statement =>
            schedule = FilterUpdateSchedule.Named(Sqlite.ColumnText(statement, 0)));
        return schedule ?? FilterUpdateSchedule.Automatic;
    }

    private HashSet<Guid> ReadHeldFilterLists() {
        var held = new HashSet<Guid>();
        Rows("SELECT id FROM device_filter_list_held", statement => {
            if (Identity(statement, 0) is { } id) held.Add(id);
        });
        return held;
    }

    private Dictionary<Guid, FilterListScope> ReadFilterListScopes() {
        var scopes = new Dictionary<Guid, FilterListScope>();
        Rows("SELECT id, reach, sites FROM device_filter_list_scope", statement => {
            if (Identity(statement, 0) is { } id && FilterListReach.Named(Sqlite.ColumnText(statement, 1)) is { } reach)
                scopes[id] = new(reach, Sqlite.ColumnText(statement, 2).Split(',', StringSplitOptions.RemoveEmptyEntries));
        });
        return scopes;
    }

    /// The sites where Spaces block nothing, in the order they were added. A
    /// row whose Space or origin does not read is left out.
    private List<SiteContentBlocking> ReadBlockingSites() {
        var sites = new List<SiteContentBlocking>();
        Rows("SELECT space, scheme, host, port FROM device_blocking_site ORDER BY position", statement => {
            if (Identity(statement, 0) is not { } space) return;
            var origin = new SiteOrigin(Sqlite.ColumnText(statement, 1), Sqlite.ColumnText(statement, 2),
                Sqlite.sqlite3_column_int(statement, 3));
            if (origin.IsValid) sites.Add(new(space, origin));
        });
        return sites;
    }

    /// The filter lists the person added, in order. A row whose identity does
    /// not read is left out.
    private List<CustomFilterList> ReadCustomFilterLists() {
        var lists = new List<CustomFilterList>();
        const string query = "SELECT list.id, url, is_on, name, summary, category FROM device_custom_filter_list AS list "
            + "LEFT JOIN device_custom_filter_list_info AS info ON info.id = list.id ORDER BY position";
        Rows(query, statement => {
            string? Text(int column) => Sqlite.ColumnText(statement, column) is { Length: > 0 } text ? text : null;
            if (Identity(statement, 0) is { } id)
                lists.Add(new(id, Text(1), Sqlite.sqlite3_column_int(statement, 2) != 0, Text(3), Text(4),
                    FilterListGroup.Named(Text(5)) ?? FilterListGroup.Custom));
        });
        return lists;
    }

    /// The person's own filters, or none.
    private string ReadCustomFilters() {
        string text = "";
        Rows("SELECT text FROM device_custom_filters", statement => text = Sqlite.ColumnText(statement, 0));
        return text;
    }

    /// The search catalog the store keeps, or null when it keeps none or it does not read.
    private SearchCatalog? ReadSearchCatalog() {
        string? document = null;
        Rows("SELECT document FROM device_search_catalog", statement => document = Sqlite.ColumnText(statement, 0));
        return SearchCatalogDocument.Read(document);
    }

    /// Each persistent Space's palette memory that reads, by Space.
    private Dictionary<Guid, PaletteMemory> ReadPaletteMemories() {
        var memories = new Dictionary<Guid, PaletteMemory>();
        Rows("SELECT space, document FROM device_palette", statement => {
            if (Identity(statement, 0) is { } space && PaletteMemoryDocument.Read(Sqlite.ColumnText(statement, 1)) is { } memory)
                memories[space] = memory;
        });
        return memories;
    }

    /// The person's preference remains available even in a single-engine product.
    private EngineKind? ReadDefaultEngine() {
        EngineKind? engine = null;
        Rows("SELECT engine FROM device_engine WHERE id = 0", statement => engine = EngineKind.Named(Sqlite.ColumnText(statement, 0)));
        return engine;
    }

    private List<SavedWindow> ReadWindows() {
        var windows = new Dictionary<Guid, (Guid ShownSpace, long Used)>();
        var tabs = new List<(Guid Window, ShownTab Tab)>();
        var shares = new List<(Guid Window, Guid Group, double Share)>();
        Rows("SELECT id, shown_space, used FROM device_window", statement => {
            if (Identity(statement, 0) is { } id && Identity(statement, 1) is { } shown)
                windows[id] = (shown, Sqlite.sqlite3_column_int64(statement, 2));
        });
        Rows("SELECT window, space, tab FROM device_window_tab", statement => {
            if (Identity(statement, 0) is { } window && Identity(statement, 1) is { } space)
                tabs.Add((window, new ShownTab(space, Sqlite.ColumnIsNull(statement, 2) ? null : Identity(statement, 2))));
        });
        Rows("SELECT window, split_group, share FROM device_window_split ORDER BY window, split_group, position", statement => {
            if (Identity(statement, 0) is { } window && Identity(statement, 1) is { } group)
                shares.Add((window, group, Sqlite.sqlite3_column_double(statement, 2)));
        });
        return [.. windows.Select(window => new SavedWindow(window.Key, window.Value.ShownSpace,
            [.. tabs.Where(tab => tab.Window == window.Key).Select(tab => tab.Tab)],
            [.. shares.Where(share => share.Window == window.Key).GroupBy(share => share.Group)
                .Select(group => new SplitColumnShares(group.Key, [.. group.Select(share => share.Share)]))],
            window.Value.Used)).OrderBy(record => record.Used)];
    }

    /// The saved windows the next launch reopens, back to front.
    private List<Guid> ReadReopening() {
        var windows = new List<Guid>();
        Rows("SELECT id FROM device_window_reopen ORDER BY position", statement => {
            if (Identity(statement, 0) is { } id) windows.Add(id);
        });
        return windows;
    }

    private List<SitePermissionRecord> ReadSitePermissions() {
        var records = new List<SitePermissionRecord>();
        Rows("SELECT id, space, scheme, host, port, permission, detail, decision, modified_at FROM device_site_permission "
            + "ORDER BY position", statement => {
                if (Identity(statement, 0) is not { } id || Identity(statement, 1) is not { } space
                    || SitePermission.Named(Sqlite.ColumnText(statement, 5)) is not { } permission
                    || SitePermissionDecision.Named(Sqlite.ColumnText(statement, 7)) is not { } decision) return;
                records.Add(new(id, space,
                    new SiteOrigin(Sqlite.ColumnText(statement, 2), Sqlite.ColumnText(statement, 3), Sqlite.sqlite3_column_int(statement, 4)),
                    permission, Sqlite.ColumnIsNull(statement, 6) ? null : Sqlite.ColumnText(statement, 6), decision,
                    Sqlite.sqlite3_column_double(statement, 8)));
            });
        return records;
    }

    /// The tab groups whose folders follow them, in storage order. A group a
    /// later release names by an engine or color this one cannot read is left
    /// out.
    private List<TabGroupRecord> ReadTabGroups() {
        var groups = new List<TabGroupRecord>();
        Rows("SELECT id, space, engine, title, color FROM device_tab_group ORDER BY position", statement => {
            if (Identity(statement, 0) is { } id && Identity(statement, 1) is { } space
                && EngineKind.Named(Sqlite.ColumnText(statement, 2)) is { } engine
                && TabGroupColor.Named(Sqlite.ColumnText(statement, 4)) is { } color)
                groups.Add(new(id, space, engine, Sqlite.ColumnText(statement, 3), color));
        });
        return groups;
    }

    /// The site engine choices, least recent first. A row naming an engine
    /// this build does not know is left out.
    private List<SiteEngineChoice> ReadSiteEngines() {
        var choices = new List<SiteEngineChoice>();
        Rows("SELECT scheme, host, port, engine FROM device_site_engine ORDER BY position", statement => {
            if (EngineKind.Named(Sqlite.ColumnText(statement, 3)) is not { } engine) return;
            var origin = new SiteOrigin(Sqlite.ColumnText(statement, 0), Sqlite.ColumnText(statement, 1),
                Sqlite.sqlite3_column_int(statement, 2));
            if (origin.IsValid) choices.Add(new(null, origin, engine));
        });
        return choices;
    }

    /// The zoom each profile keeps for its hosts, least recent first. A row
    /// whose profile, host or zoom does not read is left out.
    private List<SiteZoomChoice> ReadSiteZoom() {
        var choices = new List<SiteZoomChoice>();
        Rows("SELECT profile, host, factor FROM device_site_zoom ORDER BY position", statement => {
            var host = Sqlite.ColumnText(statement, 1);
            var factor = Sqlite.sqlite3_column_double(statement, 2);
            if (Identity(statement, 0) is { } profile && host.Length is > 0 and <= SiteOrigin.MaximumHostLength
                && host == host.ToLowerInvariant().TrimEnd('.') && Uri.CheckHostName(host.Trim('[', ']')) != UriHostNameType.Unknown
                && SiteZoomLedger.Allows(factor))
                choices.Add(new(profile, host, factor));
        });
        return choices;
    }

    /// What Ohm blocked, by profile and day. A row that does not read is left
    /// out.
    private ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>> ReadPrivacyReport() {
        var days = new Dictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>.Builder>();
        Rows("SELECT profile, day, website, tracker, requests FROM device_privacy_report", statement => {
            var pair = new PrivacyReportPair(Sqlite.ColumnText(statement, 2), Sqlite.ColumnText(statement, 3));
            long requests = Sqlite.sqlite3_column_int64(statement, 4);
            if (Identity(statement, 0) is not { } profile || pair.Website.Length == 0 || pair.Tracker.Length == 0
                || requests is <= 0 or > int.MaxValue) return;
            var day = new PrivacyReportDay(profile, (int)Sqlite.sqlite3_column_int64(statement, 1));
            if (!days.TryGetValue(day, out var pairs)) days[day] = pairs = ImmutableDictionary.CreateBuilder<PrivacyReportPair, int>();
            pairs[pair] = (int)requests;
        });
        return days.ToImmutableDictionary(day => day.Key, day => day.Value.ToImmutable());
    }

    /// Each profile's extensions, by profile. One that does not read is left
    /// out, and its engines report what they keep again.
    private Dictionary<Guid, ExtensionLibrary> ReadExtensions() {
        var libraries = new Dictionary<Guid, ExtensionLibrary>();
        Rows("SELECT profile, document FROM device_extensions", statement => {
            if (Identity(statement, 0) is { } profile && ExtensionLibraryDocument.Read(Sqlite.ColumnText(statement, 1)) is { } library)
                libraries[profile] = library;
        });
        return libraries;
    }

    /// Each command's choices: no key is a command left without one, and a
    /// preference this build does not know is left out.
    private ShortcutOverrides ReadShortcuts() {
        var choices = new List<KeyValuePair<string, ShortcutChord?>>();
        Rows("SELECT command, key, special, modifiers FROM device_shortcut ORDER BY command", statement => {
            string command = Sqlite.ColumnText(statement, 0);
            if (Sqlite.ColumnIsNull(statement, 1)) {
                choices.Add(new(command, null));
                return;
            }
            string key = Sqlite.ColumnText(statement, 1);
            int modifiers = Sqlite.sqlite3_column_int(statement, 3);
            bool special = Sqlite.sqlite3_column_int(statement, 2) != 0;
            if (special ? ShortcutSpecialKey.Named(key) is null : key.Length is 0 or > ShortcutChord.MaximumCharacterLength) return;
            choices.Add(new(command, special ? ShortcutChord.Special(key, modifiers) : ShortcutChord.Character(key, modifiers)));
        });
        var preferences = new List<KeyValuePair<string, ShortcutPreference>>();
        Rows("SELECT command, preference FROM device_shortcut_preference ORDER BY command", statement => {
            if (ShortcutPreference.Named(Sqlite.ColumnText(statement, 1)) is { } preference)
                preferences.Add(new(Sqlite.ColumnText(statement, 0), preference));
        });
        return ShortcutOverrides.Restore(choices, preferences);
    }

    /// The link preferences, each value that does not read keeping its
    /// default: a device that never chose any holds no rows.
    private LinkPreferences ReadLinks() {
        var links = LinkPreferences.Default;
        Rows("SELECT destination, destination_space, peek_modifier, archive_policy FROM device_link", statement => links = links with {
            Destination = ExternalLinkDestination.Named(Sqlite.ColumnText(statement, 0)) ?? links.Destination,
            DestinationSpaceId = Identity(statement, 1),
            PeekModifier = LinkPeekModifier.Named(Sqlite.ColumnText(statement, 2)) ?? links.PeekModifier,
            ArchivePolicy = QuickWindowArchivePolicy.Named(Sqlite.ColumnText(statement, 3)) ?? links.ArchivePolicy
        });
        Rows("SELECT name, is_on FROM device_link_behavior", statement => {
            if (LinkBehavior.Named(Sqlite.ColumnText(statement, 0)) is { } behavior)
                links = behavior.Setting(links, Sqlite.sqlite3_column_int(statement, 1) != 0);
        });
        var routes = new List<LinkRoute>();
        // A release without the opt-in can still edit routes. Only retain consent for the rule as it was approved.
        Rows("SELECT route.id, route.enabled, route.match, route.pattern, route.space, opted.id IS NOT NULL "
            + "FROM device_link_route route LEFT JOIN device_link_internal_consent opted ON opted.id = route.id "
            + "AND opted.enabled = route.enabled AND opted.match = route.match AND opted.pattern = route.pattern AND opted.space = route.space "
            + "ORDER BY route.position",
            statement => {
                if (Identity(statement, 0) is { } id && LinkRouteMatch.Named(Sqlite.ColumnText(statement, 2)) is { } match
                    && Identity(statement, 4) is { } space)
                    routes.Add(new(id, Sqlite.sqlite3_column_int(statement, 1) != 0, match, Sqlite.ColumnText(statement, 3), space,
                        IncludesInternalLinks: Sqlite.sqlite3_column_int(statement, 5) != 0));
            });
        var sites = new List<RememberedSite>();
        Rows("SELECT site, space FROM device_link_site ORDER BY position", statement => {
            if (Identity(statement, 1) is { } space) sites.Add(new(Sqlite.ColumnText(statement, 0), space));
        });
        return links with { Routes = routes, RememberedSites = sites };
    }

    /// The unfinished manual setup, or null when the store keeps none or it
    /// does not read.
    private KeptSetupDraft? ReadSetupDraft() {
        string? document = null;
        Rows("SELECT document FROM device_setup_draft", statement => document = Sqlite.ColumnText(statement, 0));
        return KeptSetupDraft.Read(document);
    }

    /// Whether this device has completed setup: never, until the store says so.
    private bool ReadSetupCompleted() {
        bool completed = false;
        Rows("SELECT completed FROM device_setup", statement => completed = Sqlite.sqlite3_column_int(statement, 0) != 0);
        return completed;
    }

    /// Whether a launch was reopening its windows' pages: not, until the store
    /// says so.
    private bool ReadReopeningPages() {
        bool reopening = false;
        Rows("SELECT reopening_pages FROM device_launch", statement => reopening = Sqlite.sqlite3_column_int(statement, 0) != 0);
        return reopening;
    }

    /// The release this device launched last, or null before one was kept.
    private string? ReadLaunchedRelease() {
        string? version = null;
        Rows("SELECT version FROM device_release", statement => version = Sqlite.ColumnText(statement, 0));
        return version;
    }

    private HashSet<DeviceAdoption> ReadAdoptions() {
        var adoptions = new HashSet<DeviceAdoption>();
        foreach (var table in new[] { "device_marker", "device_adoption" })
            Rows($"SELECT name FROM {table}", statement => {
                if (DeviceAdoption.Marked(Sqlite.ColumnText(statement, 0)) is { } adoption) adoptions.Add(adoption);
            });
        return adoptions;
    }

    /// Writes `records` over what the device store holds, rewriting only the
    /// parts that differ from `written`, which the store holds now; with null,
    /// every part. The caller runs it inside a transaction.
    public void WriteDevice(DeviceRecords records, DeviceRecords? written) {
        foreach (var part in DevicePart.All) part.Write(this, records, written);
    }

    internal void WritePages(PagePreferences pages) {
        Execute("DELETE FROM device_pages");
        Insert("INSERT INTO device_pages(id, default_zoom, background_activity, high_frame_rate) VALUES(0,?,?,?)", statement => {
            Checked(Sqlite.sqlite3_bind_double(statement, 1, pages.DefaultZoom));
            Bind(statement, 2, pages.BackgroundActivity.Name);
            Checked(Sqlite.sqlite3_bind_int64(statement, 3, pages.AllowsHighFrameRate ? 1 : 0));
        });
    }

    internal void WriteDownloads(IReadOnlyList<SpaceDownloadPreferences> downloads) {
        Execute("DELETE FROM device_space_download");
        InsertInOrder("INSERT INTO device_space_download(space, asks, folder_name, folder_token, position) VALUES(?,?,?,?,?)",
            downloads, (statement, space, index) => {
                Bind(statement, 1, Spelling(space.SpaceId));
                Checked(Sqlite.sqlite3_bind_int64(statement, 2, space.AsksWhereToSave ? 1 : 0));
                Bind(statement, 3, space.Folder?.Name);
                Checked(space.Folder is { } folder ? Sqlite.BindBlob(statement, 4, folder.Token) : Sqlite.BindNull(statement, 4));
                Checked(Sqlite.sqlite3_bind_int64(statement, 5, index));
            });
    }

    internal void WriteSiteControlTopActions(IReadOnlyList<SiteControlAction> actions) {
        Execute("DELETE FROM device_site_control_action");
        InsertInOrder("INSERT INTO device_site_control_action(slot, action) VALUES(?,?)", actions, (statement, action, index) => {
            Checked(Sqlite.sqlite3_bind_int64(statement, 1, index));
            Bind(statement, 2, action.Name);
        });
    }

    internal void WriteSyncsWithICloud(bool syncs) {
        Execute("DELETE FROM device_cloud_sync");
        Insert("INSERT INTO device_cloud_sync(id, enabled) VALUES(0,?)",
            statement => Checked(Sqlite.sqlite3_bind_int64(statement, 1, syncs ? 1 : 0)));
    }

    /// The search catalog as its one document, or no row before it was first restored.
    internal void WriteSearchCatalog(SearchCatalog? catalog) {
        Execute("DELETE FROM device_search_catalog");
        if (catalog is null) return;
        Insert("INSERT INTO device_search_catalog(id, document) VALUES(0,?)",
            statement => Bind(statement, 1, SearchCatalogDocument.Write(catalog)));
    }

    /// Each Space's palette memory that differs from what was written, and no
    /// row for a Space whose memory went.
    internal void WritePaletteMemories(IReadOnlyDictionary<Guid, PaletteMemory> memories, IReadOnlyDictionary<Guid, PaletteMemory>? written) {
        if (written is null) Execute("DELETE FROM device_palette");
        foreach (var gone in written?.Keys.Where(space => !memories.ContainsKey(space)) ?? [])
            Insert("DELETE FROM device_palette WHERE space = ?", statement => Bind(statement, 1, Spelling(gone)));
        foreach (var (space, memory) in memories) {
            if (written is not null && written.TryGetValue(space, out var kept) && ReferenceEquals(kept, memory)) continue;
            Insert("INSERT OR REPLACE INTO device_palette(space, document) VALUES(?,?)", statement => {
                Bind(statement, 1, Spelling(space));
                Bind(statement, 2, PaletteMemoryDocument.Write(memory));
            });
        }
    }

    /// Each synced setting that changed since `written`, and every note.
    internal void WriteSettingsSync(DeviceRecords records, DeviceRecords? written) {
        var (settings, before) = (records.SettingsLedger.Settings, written?.SettingsLedger.Settings);
        if (before is null) Execute("DELETE FROM device_synced_setting");
        foreach (var gone in before?.Keys.Where(id => !settings.ContainsKey(id)) ?? [])
            Insert("DELETE FROM device_synced_setting WHERE id = ?", statement => Bind(statement, 1, Spelling(gone)));
        foreach (var (id, kept) in settings) {
            if (before is not null && before.TryGetValue(id, out var old) && ReferenceEquals(old, kept)) continue;
            Insert("INSERT OR REPLACE INTO device_synced_setting(id, document) VALUES(?,?)", statement => {
                Bind(statement, 1, Spelling(id));
                Bind(statement, 2, kept.Encoded());
            });
        }
        Execute("DELETE FROM device_sync_note");
        var notes = records.SyncPartsOff.Select(part => (OffNote, part.Name))
            .Concat(records.SettingsLedger.SentPieces.Select(piece => (SentNote, piece.ToString("D"))))
            .Concat(records.SettingsLedger.Begun.Select(area => (BegunNote, area)));
        foreach (var (kind, value) in notes)
            Insert("INSERT INTO device_sync_note(kind, value) VALUES(?,?)", statement => {
                Bind(statement, 1, kind);
                Bind(statement, 2, value);
            });
    }

    /// The tab groups in order, each engine and color by its `Name`.
    internal void WriteTabGroups(IReadOnlyList<TabGroupRecord> groups) {
        Execute("DELETE FROM device_tab_group");
        InsertInOrder("INSERT INTO device_tab_group(id, space, engine, title, color, position) VALUES(?,?,?,?,?,?)",
            groups, (statement, group, index) => {
                Bind(statement, 1, Spelling(group.Id));
                Bind(statement, 2, Spelling(group.SpaceId));
                Bind(statement, 3, group.Engine.Name);
                Bind(statement, 4, group.Title);
                Bind(statement, 5, group.Color.Name);
                Checked(Sqlite.sqlite3_bind_int64(statement, 6, index));
            });
    }

    internal void WriteWindows(IReadOnlyList<SavedWindow> windows) {
        foreach (var table in new[] { "device_window", "device_window_tab", "device_window_split" }) Execute($"DELETE FROM {table}");
        foreach (var window in windows) {
            Insert("INSERT INTO device_window(id, shown_space, used) VALUES(?,?,?)", statement => {
                Bind(statement, 1, Spelling(window.Id));
                Bind(statement, 2, Spelling(window.ShownSpaceId));
                Checked(Sqlite.sqlite3_bind_int64(statement, 3, window.Used));
            });
            foreach (var tab in window.Tabs)
                Insert("INSERT INTO device_window_tab(window, space, tab) VALUES(?,?,?)", statement => {
                    Bind(statement, 1, Spelling(window.Id));
                    Bind(statement, 2, Spelling(tab.SpaceId));
                    Bind(statement, 3, tab.TabId is { } id ? Spelling(id) : null);
                });
            foreach (var group in window.Shares)
                for (int position = 0; position < group.Shares.Count; position++) {
                    int column = position;
                    Insert("INSERT INTO device_window_split(window, split_group, position, share) VALUES(?,?,?,?)", statement => {
                        Bind(statement, 1, Spelling(window.Id));
                        Bind(statement, 2, Spelling(group.GroupId));
                        Checked(Sqlite.sqlite3_bind_int64(statement, 3, column));
                        Checked(Sqlite.sqlite3_bind_double(statement, 4, group.Shares[column]));
                    });
                }
        }
    }

    /// The saved windows the next launch reopens, in order, back to front.
    internal void WriteReopening(IReadOnlyList<Guid> windows) {
        Execute("DELETE FROM device_window_reopen");
        InsertInOrder("INSERT INTO device_window_reopen(id, position) VALUES(?,?)", windows, (statement, window, index) => {
            Bind(statement, 1, Spelling(window));
            Checked(Sqlite.sqlite3_bind_int64(statement, 2, index));
        });
    }

    /// The choices in storage order, with every value exactly as the record
    /// holds it: the capability and decision by `Name`, the time as the double
    /// it was.
    internal void WriteSitePermissions(IReadOnlyList<SitePermissionRecord> records) {
        Execute("DELETE FROM device_site_permission");
        InsertInOrder("INSERT INTO device_site_permission(id, space, scheme, host, port, permission, detail, decision, modified_at, position) "
            + "VALUES(?,?,?,?,?,?,?,?,?,?)",
            records, (statement, record, index) => {
                Bind(statement, 1, Spelling(record.Id));
                Bind(statement, 2, Spelling(record.Space));
                Bind(statement, 3, record.Origin.Scheme);
                Bind(statement, 4, record.Origin.Host);
                Checked(Sqlite.sqlite3_bind_int64(statement, 5, record.Origin.Port));
                Bind(statement, 6, record.Permission.Name);
                Bind(statement, 7, record.Detail);
                Bind(statement, 8, record.Decision.Name);
                Checked(Sqlite.sqlite3_bind_double(statement, 9, record.ModifiedAt));
                Checked(Sqlite.sqlite3_bind_int64(statement, 10, index));
            });
    }

    /// The person's explicit default, absent while following the composition.
    internal void WriteDefaultEngine(EngineKind? engine) {
        Execute("DELETE FROM device_engine");
        if (engine is not null)
            Insert("INSERT INTO device_engine(id, engine) VALUES(0,?)", statement => Bind(statement, 1, engine.Name));
    }

    /// The site engine choices, least recent first, each engine by `Name`.
    internal void WriteSiteEngines(IReadOnlyList<SiteEngineChoice> choices) {
        Execute("DELETE FROM device_site_engine");
        InsertInOrder("INSERT INTO device_site_engine(scheme, host, port, engine, position) VALUES(?,?,?,?,?)",
            choices, (statement, choice, index) => {
                Bind(statement, 1, choice.Origin.Scheme);
                Bind(statement, 2, choice.Origin.Host);
                Checked(Sqlite.sqlite3_bind_int64(statement, 3, choice.Origin.Port));
                Bind(statement, 4, choice.Engine.Name);
                Checked(Sqlite.sqlite3_bind_int64(statement, 5, index));
            });
    }

    /// How Ohm looks on this device, over the document the store holds, so
    /// what a later build added to it stays.
    internal void WriteAppearance(DeviceAppearance appearance) {
        string document = DeviceAppearanceDocument.Write(appearance, KeptAppearance());
        Execute("DELETE FROM device_appearance");
        Insert("INSERT INTO device_appearance(id, document) VALUES(0,?)", statement => Bind(statement, 1, document));
    }

    /// The zoom each profile keeps for its hosts, least recent first.
    internal void WriteSiteZoom(IReadOnlyList<SiteZoomChoice> choices) {
        Execute("DELETE FROM device_site_zoom");
        InsertInOrder("INSERT INTO device_site_zoom(profile, host, factor, position) VALUES(?,?,?,?)",
            choices, (statement, choice, index) => {
                Bind(statement, 1, Spelling(choice.ProfileId));
                Bind(statement, 2, choice.Host);
                Checked(Sqlite.sqlite3_bind_double(statement, 3, choice.Factor));
                Checked(Sqlite.sqlite3_bind_int64(statement, 4, index));
            });
    }

    /// What Ohm blocked, by profile and day: only the days `written` does not
    /// already hold are rewritten, and the ones that went are removed.
    internal void WritePrivacyReport(ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>> days,
        ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>>? written) {
        if (written is null) Execute("DELETE FROM device_privacy_report");
        foreach (var (day, pairs) in written ?? days.Clear())
            if (!ReferenceEquals(days.GetValueOrDefault(day), pairs))
                Insert("DELETE FROM device_privacy_report WHERE profile = ? AND day = ?", statement => {
                    Bind(statement, 1, Spelling(day.ProfileId));
                    Checked(Sqlite.sqlite3_bind_int64(statement, 2, day.Day));
                });
        foreach (var (day, pairs) in days) {
            if (ReferenceEquals(written?.GetValueOrDefault(day), pairs)) continue;
            foreach (var (pair, requests) in pairs)
                Insert("INSERT INTO device_privacy_report(profile, day, website, tracker, requests) VALUES(?,?,?,?,?)", statement => {
                    Bind(statement, 1, Spelling(day.ProfileId));
                    Checked(Sqlite.sqlite3_bind_int64(statement, 2, day.Day));
                    Bind(statement, 3, pair.Website);
                    Bind(statement, 4, pair.Tracker);
                    Checked(Sqlite.sqlite3_bind_int64(statement, 5, requests));
                });
        }
    }

    /// Each profile's extensions, as one document.
    internal void WriteExtensions(IReadOnlyDictionary<Guid, ExtensionLibrary> libraries) {
        Execute("DELETE FROM device_extensions");
        foreach (var (profile, library) in libraries)
            Insert("INSERT INTO device_extensions(profile, document) VALUES(?,?)", statement => {
                Bind(statement, 1, Spelling(profile));
                Bind(statement, 2, ExtensionLibraryDocument.Write(library));
            });
    }

    /// Each command's choices, with the modifier mask's every bit; a command
    /// left without a chord has no key, and a preference is kept by its name.
    internal void WriteShortcuts(ShortcutOverrides shortcuts) {
        Execute("DELETE FROM device_shortcut");
        Execute("DELETE FROM device_shortcut_preference");
        foreach (var (command, preference) in shortcuts.Preferences)
            Insert("INSERT INTO device_shortcut_preference(command, preference) VALUES(?,?)", statement => {
                Bind(statement, 1, command);
                Bind(statement, 2, preference.Name);
            });
        foreach (var (command, chord) in shortcuts.Chords)
            Insert("INSERT INTO device_shortcut(command, key, special, modifiers) VALUES(?,?,?,?)", statement => {
                Bind(statement, 1, command);
                Bind(statement, 2, chord?.Key);
                Checked(Sqlite.sqlite3_bind_int64(statement, 3, chord?.IsSpecial == true ? 1 : 0));
                Checked(Sqlite.sqlite3_bind_int64(statement, 4, chord?.Modifiers ?? 0));
            });
    }

    /// The link preferences: the fixed sets by `Name`, each on-or-off
    /// preference under its behavior's `Name`, and the routes and remembered
    /// sites in order.
    internal void WriteLinks(LinkPreferences links) {
        foreach (var table in new[] { "device_link", "device_link_behavior", "device_link_route", "device_link_internal_consent", "device_link_site" })
            Execute($"DELETE FROM {table}");
        Insert("INSERT INTO device_link(id, destination, destination_space, peek_modifier, archive_policy) VALUES(0,?,?,?,?)", statement => {
            Bind(statement, 1, links.Destination.Name);
            Bind(statement, 2, links.DestinationSpaceId is { } space ? Spelling(space) : null);
            Bind(statement, 3, links.PeekModifier.Name);
            Bind(statement, 4, links.ArchivePolicy.Name);
        });
        foreach (var behavior in LinkBehavior.All)
            Insert("INSERT INTO device_link_behavior(name, is_on) VALUES(?,?)", statement => {
                Bind(statement, 1, behavior.Name);
                Checked(Sqlite.sqlite3_bind_int64(statement, 2, behavior.IsOn(links) ? 1 : 0));
            });
        InsertInOrder("INSERT INTO device_link_route(id, enabled, match, pattern, space, position) VALUES(?,?,?,?,?,?)",
            links.Routes, (statement, route, index) => {
                Bind(statement, 1, Spelling(route.Id));
                Checked(Sqlite.sqlite3_bind_int64(statement, 2, route.IsEnabled ? 1 : 0));
                Bind(statement, 3, route.Match.Name);
                Bind(statement, 4, route.Pattern);
                Bind(statement, 5, Spelling(route.DestinationSpaceId));
                Checked(Sqlite.sqlite3_bind_int64(statement, 6, index));
            });
        foreach (var route in links.Routes.Where(candidate => candidate.IncludesInternalLinks))
            Insert("INSERT INTO device_link_internal_consent(id, enabled, match, pattern, space) VALUES(?,?,?,?,?)", statement => {
                Bind(statement, 1, Spelling(route.Id));
                Checked(Sqlite.sqlite3_bind_int64(statement, 2, route.IsEnabled ? 1 : 0));
                Bind(statement, 3, route.Match.Name);
                Bind(statement, 4, route.Pattern);
                Bind(statement, 5, Spelling(route.DestinationSpaceId));
            });
        InsertInOrder("INSERT INTO device_link_site(site, space, position) VALUES(?,?,?)",
            links.RememberedSites, (statement, remembered, index) => {
                Bind(statement, 1, remembered.Site);
                Bind(statement, 2, Spelling(remembered.SpaceId));
                Checked(Sqlite.sqlite3_bind_int64(statement, 3, index));
            });
    }

    /// The unfinished manual setup as its one document, or no row for none.
    internal void WriteSetupDraft(KeptSetupDraft? draft) {
        Execute("DELETE FROM device_setup_draft");
        if (draft is null) return;
        Insert("INSERT INTO device_setup_draft(id, document) VALUES(0,?)", statement => Bind(statement, 1, draft.Document));
    }

    internal void WriteContentBlocking(bool? blocks, IReadOnlyDictionary<FilterList, bool> choices) {
        Execute("DELETE FROM device_content_blocking");
        if (blocks is { } on)
            Insert("INSERT INTO device_content_blocking(id, level) VALUES(0,?)", statement => Bind(statement, 1, on ? OnLevel : OffLevel));
        Execute("DELETE FROM device_filter_list");
        foreach (var (list, isOn) in choices)
            Insert("INSERT INTO device_filter_list(name, is_on) VALUES(?,?)", statement => {
                Bind(statement, 1, list.Name);
                Checked(Sqlite.sqlite3_bind_int64(statement, 2, isOn ? 1 : 0));
            });
    }

    internal void WriteFilterUpdates(FilterUpdateSchedule schedule, IReadOnlySet<Guid> held) {
        Execute("DELETE FROM device_filter_schedule");
        Insert("INSERT INTO device_filter_schedule(id, schedule) VALUES(0,?)", statement => Bind(statement, 1, schedule.Name));
        Execute("DELETE FROM device_filter_list_held");
        foreach (var id in held)
            Insert("INSERT INTO device_filter_list_held(id) VALUES(?)", statement => Bind(statement, 1, Spelling(id)));
    }

    internal void WriteFilterListScopes(IReadOnlyDictionary<Guid, FilterListScope> scopes) {
        Execute("DELETE FROM device_filter_list_scope");
        foreach (var (id, scope) in scopes)
            Insert("INSERT INTO device_filter_list_scope(id, reach, sites) VALUES(?,?,?)", statement => {
                Bind(statement, 1, Spelling(id));
                Bind(statement, 2, scope.Reach.Name);
                Bind(statement, 3, string.Join(',', scope.Sites));
            });
    }

    internal void WriteBlockingSites(IReadOnlyList<SiteContentBlocking> sites) {
        Execute("DELETE FROM device_blocking_site");
        InsertInOrder("INSERT INTO device_blocking_site(space, scheme, host, port, position) VALUES(?,?,?,?,?)",
            sites, (statement, site, index) => {
                Bind(statement, 1, Spelling(site.SpaceId));
                Bind(statement, 2, site.Origin.Scheme);
                Bind(statement, 3, site.Origin.Host);
                Checked(Sqlite.sqlite3_bind_int64(statement, 4, site.Origin.Port));
                Checked(Sqlite.sqlite3_bind_int64(statement, 5, index));
            });
    }

    internal void WriteCustomFilterLists(IReadOnlyList<CustomFilterList> lists) {
        Execute("DELETE FROM device_custom_filter_list");
        InsertInOrder("INSERT INTO device_custom_filter_list(id, url, is_on, position) VALUES(?,?,?,?)",
            lists, (statement, list, index) => {
                Bind(statement, 1, Spelling(list.Id));
                Bind(statement, 2, list.Url ?? "");
                Checked(Sqlite.sqlite3_bind_int64(statement, 3, list.IsOn ? 1 : 0));
                Checked(Sqlite.sqlite3_bind_int64(statement, 4, index));
            });
        Execute("DELETE FROM device_custom_filter_list_info");
        foreach (var list in lists)
            Insert("INSERT INTO device_custom_filter_list_info(id, name, summary, category) VALUES(?,?,?,?)", statement => {
                Bind(statement, 1, Spelling(list.Id));
                Bind(statement, 2, list.Name ?? "");
                Bind(statement, 3, list.Summary ?? "");
                Bind(statement, 4, list.Group.Name);
            });
    }

    internal void WriteCustomFilters(string text) {
        Execute("DELETE FROM device_custom_filters");
        if (text.Length == 0) return;
        Insert("INSERT INTO device_custom_filters(id, text) VALUES(0,?)", statement => Bind(statement, 1, text));
    }

    internal void WriteReopeningPages(bool reopening) {
        Execute("DELETE FROM device_launch");
        Insert("INSERT INTO device_launch(id, reopening_pages) VALUES(0,?)",
            statement => Checked(Sqlite.sqlite3_bind_int64(statement, 1, reopening ? 1 : 0)));
    }

    /// The release launched last, or no row before one was kept.
    internal void WriteLaunchedRelease(string? version) {
        Execute("DELETE FROM device_release");
        if (version is null) return;
        Insert("INSERT INTO device_release(id, version) VALUES(0,?)", statement => Bind(statement, 1, version));
    }

    internal void WriteSetupCompleted(bool completed) {
        Execute("DELETE FROM device_setup");
        Insert("INSERT INTO device_setup(id, completed) VALUES(0,?)", statement => Checked(Sqlite.sqlite3_bind_int64(statement, 1, completed ? 1 : 0)));
    }

    /// Every adoption goes into `device_adoption`; the ones an older build
    /// knows also go into `device_marker`, which that build reads and rewrites.
    /// An adoption is never undone, so the markers are only ever added: a
    /// write of records captured before an adoption another save recorded
    /// keeps its marker.
    internal void WriteAdoptions(IReadOnlySet<DeviceAdoption> adoptions) {
        foreach (var adoption in DeviceAdoption.All.Where(adoptions.Contains)) MarkAdopted(adoption);
    }

    /// Records `adoption` as done. The caller runs it inside a transaction.
    public void MarkAdopted(DeviceAdoption adoption) {
        Insert("INSERT OR IGNORE INTO device_adoption(name) VALUES(?)", statement => Bind(statement, 1, adoption.Marker));
        if (adoption.OlderBuildsRead)
            Insert("INSERT OR IGNORE INTO device_marker(name) VALUES(?)", statement => Bind(statement, 1, adoption.Marker));
    }

    #endregion

    #region Actions - Cloud transport

    /// The cloud transport's state the device store keeps, or null while it
    /// keeps none.
    public CloudTransportRecord? ReadCloudTransport() => Query(
        "SELECT record_schema, requires_full_pull, awaits_account_decision, overwrites_cloud, engine_state FROM device_cloud_transport",
        statement => {
            int result = Sqlite.sqlite3_step(statement);
            if (result == Sqlite.Done) return null;
            if (result != Sqlite.Row) throw Failure(result);
            return new CloudTransportRecord(checked((int)Sqlite.sqlite3_column_int64(statement, 0)),
                Sqlite.sqlite3_column_int64(statement, 1) != 0, Sqlite.sqlite3_column_int64(statement, 2) != 0,
                Sqlite.sqlite3_column_int64(statement, 3) != 0, Sqlite.ColumnIsNull(statement, 4) ? null : Sqlite.ColumnBlob(statement, 4));
        });

    /// Writes `record` over the cloud transport's state. The caller runs it
    /// inside a transaction.
    public void WriteCloudTransport(CloudTransportRecord record) {
        Execute("DELETE FROM device_cloud_transport");
        Insert("INSERT INTO device_cloud_transport(id, record_schema, requires_full_pull, awaits_account_decision, overwrites_cloud, "
            + "engine_state) VALUES(0,?,?,?,?,?)", statement => {
                Checked(Sqlite.sqlite3_bind_int64(statement, 1, record.RecordSchema));
                Checked(Sqlite.sqlite3_bind_int64(statement, 2, record.RequiresFullPull ? 1 : 0));
                Checked(Sqlite.sqlite3_bind_int64(statement, 3, record.AwaitsAccountDecision ? 1 : 0));
                Checked(Sqlite.sqlite3_bind_int64(statement, 4, record.OverwritesCloud ? 1 : 0));
                Checked(record.EngineState is { } state ? Sqlite.BindBlob(statement, 5, state) : Sqlite.BindNull(statement, 5));
            });
    }

    /// Forgets every record's server fields when `clearing`, then keeps those
    /// of `updated` and forgets those of `removed`. The caller runs it inside
    /// a transaction.
    public void WriteCloudFields(bool clearing, IReadOnlyList<CloudRecordFields> updated, IReadOnlyList<string> removed) {
        if (clearing) Execute("DELETE FROM device_cloud_record");
        foreach (var name in removed)
            Insert("DELETE FROM device_cloud_record WHERE name=?", statement => Bind(statement, 1, name));
        foreach (var fields in updated)
            Insert("INSERT OR REPLACE INTO device_cloud_record(name, fields, schema_version) VALUES(?,?,?)", statement => {
                Bind(statement, 1, fields.RecordName);
                Checked(Sqlite.BindBlob(statement, 2, fields.Fields));
                Checked(fields.SchemaVersion is { } schema
                    ? Sqlite.sqlite3_bind_int64(statement, 3, schema) : Sqlite.BindNull(statement, 3));
            });
    }

    /// The server fields kept of `names`; a record kept without any is left
    /// out.
    public IReadOnlyList<CloudRecordFields> ReadCloudFields(IReadOnlyList<string> names) {
        var found = new List<CloudRecordFields>();
        foreach (var name in names)
            Query("SELECT fields, schema_version FROM device_cloud_record WHERE name=?", statement => {
                Bind(statement, 1, name);
                int result = Sqlite.sqlite3_step(statement);
                if (result == Sqlite.Done) return result;
                if (result != Sqlite.Row) throw Failure(result);
                found.Add(new(name, Sqlite.ColumnBlob(statement, 0),
                    Sqlite.ColumnIsNull(statement, 1) ? null : checked((int)Sqlite.sqlite3_column_int64(statement, 1))));
                return result;
            });
        return found;
    }

    private void Rows(string sql, Action<nint> row) => Query(sql, statement => {
        while (true) {
            int result = Sqlite.sqlite3_step(statement);
            if (result == Sqlite.Done) return result;
            if (result != Sqlite.Row) throw Failure(result);
            row(statement);
        }
    });

    /// Inserts one row per item of `items` with `sql`, each bound by `bind`
    /// with the item and its position in the list.
    private void InsertInOrder<T>(string sql, IReadOnlyList<T> items, Action<nint, T, int> bind) {
        for (int position = 0; position < items.Count; position++) {
            var item = items[position];
            int index = position;
            Insert(sql, statement => bind(statement, item, index));
        }
    }

    private void Insert(string sql, Action<nint> bind) => Query(sql, statement => {
        bind(statement);
        int result = Sqlite.sqlite3_step(statement);
        return result == Sqlite.Done ? result : throw Failure(result);
    });

    private void Bind(nint statement, int index, string? value) => Checked(Sqlite.BindText(statement, index, value));

    private void Checked(int result) {
        if (result != Sqlite.Ok) throw Failure(result);
    }

    private static Guid? Identity(nint statement, int column) =>
        Guid.TryParse(Sqlite.ColumnText(statement, column), out var id) ? id : null;

    /// An identity as the store spells it.
    private static string Spelling(Guid id) => id.ToString("D").ToUpperInvariant();

    #endregion

    #region Actions - Backup

    /// Copies every committed page, WAL included, into a new standalone file
    /// at `destination` that has no sidecars.
    public void Backup(string destination) {
        var target = Open(destination, Sqlite.OpenReadWrite | Sqlite.OpenCreate);
        try {
            nint backup = Sqlite.sqlite3_backup_init(target.handle, "main", handle, "main");
            if (backup == 0) throw target.Failure(Sqlite.sqlite3_extended_errcode(target.handle));
            int step = Sqlite.sqlite3_backup_step(backup, -1);
            int finished = Sqlite.sqlite3_backup_finish(backup);
            if (step != Sqlite.Done) throw target.Failure(step);
            if (finished != Sqlite.Ok) throw target.Failure(finished);
            target.Execute("PRAGMA journal_mode=DELETE");
        } finally {
            target.Dispose();
        }
    }

    #endregion

    #region Actions - Lifetime

    public void Dispose() {
        if (handle == 0) return;
        Sqlite.sqlite3_close_v2(handle);
        handle = 0;
    }

    #endregion
}
