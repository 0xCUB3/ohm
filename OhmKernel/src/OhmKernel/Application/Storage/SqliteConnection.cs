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
    /// How the notes about sync are told apart: a part kept off, a piece of
    /// text iCloud holds, and an area that said what it has.
    private const string OffNote = "off", SentNote = "sent", BegunNote = "begun";
    private const string OffLevel = "off", OnLevel = "balanced", StrictLevel = "strict";
    /// What earlier builds called AdGuard's annoyance lists as one.
    private const string AdGuardAnnoyances = "adguard-annoyances";
    private static readonly FilterList[] AdGuardAnnoyanceLists =
        [FilterList.AdGuardPopups, FilterList.AdGuardWidgets, FilterList.AdGuardOtherAnnoyances];

    #endregion

    #region Variables

    private readonly Dictionary<string, nint> statements = new(StringComparer.Ordinal);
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
        if (!statements.TryGetValue(sql, out var statement)) {
            int prepared = Sqlite.sqlite3_prepare_v2(handle, sql, -1, out statement, 0);
            if (prepared != Sqlite.Ok) throw Failure(prepared);
            statements[sql] = statement;
        }
        try {
            return body(statement);
        } finally {
            _ = Sqlite.sqlite3_reset(statement);
            _ = Sqlite.sqlite3_clear_bindings(statement);
        }
    }

    private void Rows(string sql, Action<nint> row) => Query(sql, statement => {
        while (true) {
            int result = Sqlite.sqlite3_step(statement);
            if (result == Sqlite.Done) return result;
            if (result != Sqlite.Row) throw Failure(result);
            row(statement);
        }
    });

    private T ReadLast<T>(string sql, T fallback, Func<nint, T> read) {
        T value = fallback;
        Rows(sql, statement => value = read(statement));
        return value;
    }

    private void ClearTables(params ReadOnlySpan<string> tables) {
        foreach (string table in tables) Execute($"DELETE FROM {table}");
    }

    private void WriteSingle(string table, string sql, Action<nint> bind) {
        Execute($"DELETE FROM {table}");
        Insert(sql, bind);
    }

    private void InsertInOrder<T>(string sql, IReadOnlyList<T> items, Action<nint, T, int> bind) {
        for (int index = 0; index < items.Count; index++) {
            var item = items[index];
            int position = index;
            Insert(sql, statement => bind(statement, item, position));
        }
    }

    private void Insert(string sql, Action<nint> bind) => Query(sql, statement => {
        bind(statement);
        int result = Sqlite.sqlite3_step(statement);
        return result == Sqlite.Done ? result : throw Failure(result);
    });

    private void Bind(nint statement, int index, string? value) => Checked(Sqlite.BindText(statement, index, value));
    private void BindId(nint statement, int index, Guid id) => Bind(statement, index, Spelling(id));
    private void BindInt(nint statement, int index, long value) => Checked(Sqlite.sqlite3_bind_int64(statement, index, value));
    private void BindBool(nint statement, int index, bool value) => BindInt(statement, index, value ? 1 : 0);
    private void BindDouble(nint statement, int index, double value) => Checked(Sqlite.sqlite3_bind_double(statement, index, value));
    private void BindBlob(nint statement, int index, byte[]? value) =>
        Checked(value is null ? Sqlite.BindNull(statement, index) : Sqlite.BindBlob(statement, index, value));

    private void Checked(int result) {
        if (result != Sqlite.Ok) throw Failure(result);
    }

    private StorageException Failure(int result) =>
        new(SqliteFailure.ReasonFor(result), $"{Sqlite.Message(handle)} ({result})");

    private static string Text(nint statement, int column) => Sqlite.ColumnText(statement, column);
    private static bool Bool(nint statement, int column) => Sqlite.sqlite3_column_int(statement, column) != 0;
    private static Guid? Identity(nint statement, int column) => Guid.TryParse(Text(statement, column), out var id) ? id : null;
    private static string Spelling(Guid id) => id.ToString("D").ToUpperInvariant();

    #endregion

    #region Actions - Parts

    /// A part's bytes, or null when the table does not hold it.
    public byte[]? Read(string part) => ReadPart<byte[]?>(part, statement => ValidPart(part, Sqlite.ColumnBlob(statement, 0)));

    /// Checks a candidate without copying the stored bytes into the managed heap.
    public bool Holds(string part, byte[] data) => ReadPart(part, statement => Sqlite.BlobEquals(statement, 0, data));

    private T? ReadPart<T>(string part, Func<nint, T> read) => Query("SELECT data FROM checkpoint WHERE part=?", statement => {
        Bind(statement, 1, part);
        int result = Sqlite.sqlite3_step(statement);
        if (result == Sqlite.Done) return default;
        if (result != Sqlite.Row) throw Failure(result);
        return read(statement);
    });

    /// Every part the table holds.
    public IReadOnlyList<string> Parts() {
        var parts = new List<string>();
        Rows("SELECT part FROM checkpoint", statement => parts.Add(Text(statement, 0)));
        return parts;
    }

    /// Every part and its bytes in one scan.
    public Dictionary<string, byte[]> ReadAllParts() {
        var parts = new Dictionary<string, byte[]>(StringComparer.Ordinal);
        Rows("SELECT part, data FROM checkpoint", statement => {
            string part = Text(statement, 0);
            parts[part] = ValidPart(part, Sqlite.ColumnBlob(statement, 1));
        });
        return parts;
    }

    public void Write(string part, byte[] data) {
        if (data.Length is 0 or > MaximumPartBytes)
            throw new StorageException(StorageFailure.Unavailable, $"The part {part} is empty or too large to store.");
        Insert("INSERT INTO checkpoint(part,data) VALUES(?,?) ON CONFLICT(part) DO UPDATE SET data=excluded.data", statement => {
            Bind(statement, 1, part);
            BindBlob(statement, 2, data);
        });
    }

    public void Remove(string part) => Insert("DELETE FROM checkpoint WHERE part=?", statement => Bind(statement, 1, part));

    private static byte[] ValidPart(string part, byte[] data) =>
        data.Length is > 0 and <= MaximumPartBytes ? data
            : throw new StorageException(StorageFailure.Damaged, $"The stored part {part} is empty or too large.");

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
    public DeviceRecords ReadDevice() {
        var (off, sent, begun) = ReadSyncNotes();
        string? level = ReadLevel();
        return new(ReadWindows(), ReadReopening(), ReadSitePermissions(), ReadSiteEngines(), ReadShortcuts(),
            ReadLinks(), ReadSetupDraft(), ReadLast("SELECT completed FROM device_setup", false, s => Bool(s, 0)),
            ReadAdoptions(), ReadTabGroups(),
            ReadLast<EngineKind?>("SELECT engine FROM device_engine WHERE id = 0", null, s => EngineKind.Named(Text(s, 0)))) {
            PaletteMemories = ReadPaletteMemories(),
            SearchCatalog = SearchCatalogDocument.Read(ReadLast<string?>("SELECT document FROM device_search_catalog", null, s => Text(s, 0))),
            ReopeningPages = ReadLast("SELECT reopening_pages FROM device_launch", false, s => Bool(s, 0)),
            LaunchedRelease = ReadLast<string?>("SELECT version FROM device_release", null, s => Text(s, 0)),
            BlocksContent = level is null ? null : level != OffLevel,
            FilterSchedule = ReadLast<FilterUpdateSchedule?>("SELECT schedule FROM device_filter_schedule", null,
                s => FilterUpdateSchedule.Named(Text(s, 0))) ?? FilterUpdateSchedule.Automatic,
            HeldFilterLists = ReadIdSet("SELECT id FROM device_filter_list_held"),
            FilterListScopes = ReadFilterListScopes(),
            FilterListChoices = ReadFilterListChoices(level),
            BlockingSites = ReadBlockingSites(),
            CustomFilterLists = ReadCustomFilterLists(),
            CustomFilters = ReadLast("SELECT text FROM device_custom_filters", "", s => Text(s, 0)),
            Pages = ReadPages(),
            Downloads = ReadDownloads(),
            SyncsWithICloud = ReadLast("SELECT enabled FROM device_cloud_sync", true, s => Bool(s, 0)),
            SiteControlTopActions = ReadSiteControlTopActions(),
            SiteZoom = ReadSiteZoom(),
            PrivacyReport = ReadPrivacyReport(),
            Extensions = ReadExtensions(),
            Appearance = DeviceAppearanceDocument.Read(KeptAppearance()),
            SettingsLedger = ReadSettingsLedger(sent, begun),
            SyncPartsOff = off
        };
    }

    private (HashSet<SyncPart> Off, List<Guid> Sent, List<string> Begun) ReadSyncNotes() {
        var off = new HashSet<SyncPart>();
        var sent = new List<Guid>();
        var begun = new List<string>();
        Rows("SELECT kind, value FROM device_sync_note", statement => {
            string kind = Text(statement, 0), value = Text(statement, 1);
            if (kind == OffNote && SyncPart.Named(value) is { } part) off.Add(part);
            else if (kind == SentNote) sent.Add(Guid.Parse(value));
            else if (kind == BegunNote) begun.Add(value);
        });
        return (off, sent, begun);
    }

    private SettingsLedger ReadSettingsLedger(List<Guid> sent, List<string> begun) {
        var settings = ImmutableDictionary.CreateBuilder<Guid, KeptSetting>();
        Rows("SELECT id, document FROM device_synced_setting", statement => {
            if (Guid.TryParse(Text(statement, 0), out var id) && KeptSetting.Decoded(Text(statement, 1)) is { } kept)
                settings[id] = kept;
        });
        return new(settings.ToImmutable(), [.. sent], [.. begun]);
    }

    private string? KeptAppearance() => ReadLast<string?>("SELECT document FROM device_appearance", null, s => Text(s, 0));

    private PagePreferences ReadPages() =>
        ReadLast("SELECT default_zoom, background_activity, high_frame_rate FROM device_pages", PagePreferences.Default,
            s => new PagePreferences(PagePreferences.Bounded(Sqlite.sqlite3_column_double(s, 0)),
                BackgroundPageActivity.Named(Text(s, 1)) ?? PagePreferences.Default.BackgroundActivity, Bool(s, 2)));

    private List<SpaceDownloadPreferences> ReadDownloads() {
        var downloads = new List<SpaceDownloadPreferences>();
        Rows("SELECT space, asks, folder_name, folder_token FROM device_space_download ORDER BY position", s => {
            if (Identity(s, 0) is not { } space) return;
            var folder = Sqlite.ColumnIsNull(s, 2) || Sqlite.ColumnIsNull(s, 3) ? null
                : new DownloadFolder(Text(s, 2), Sqlite.ColumnBlob(s, 3));
            downloads.Add(new(space, Bool(s, 1), folder));
        });
        return downloads;
    }

    private List<SiteControlAction> ReadSiteControlTopActions() {
        var actions = new List<SiteControlAction>();
        Rows("SELECT action FROM device_site_control_action ORDER BY slot", s => {
            if (SiteControlAction.Named(Text(s, 0)) is { } action) actions.Add(action);
        });
        return actions;
    }

    private string? ReadLevel() {
        string? level = ReadLast<string?>("SELECT level FROM device_content_blocking", null, s => Text(s, 0));
        return level is OffLevel or OnLevel or StrictLevel ? level : null;
    }

    /// The lists that differ from what they start as. A list this build does
    /// not know is left out; the Strict level of earlier builds, and a list
    /// that others replaced, read as the lists they turned on.
    private Dictionary<FilterList, bool> ReadFilterListChoices(string? level) {
        var choices = new Dictionary<FilterList, bool>();
        bool? annoyances = null;
        Rows("SELECT name, is_on FROM device_filter_list", s => {
            string name = Text(s, 0);
            bool isOn = Bool(s, 1);
            if (FilterList.Named(name) is { } list) choices[list] = isOn;
            else if (name == AdGuardAnnoyances) annoyances = isOn;
        });
        bool strict = level == StrictLevel;
        if (strict) {
            choices.TryAdd(FilterList.AdGuardBase, true);
            choices.TryAdd(FilterList.EasyListCookie, true);
        }
        if (annoyances ?? strict)
            foreach (var list in AdGuardAnnoyanceLists) choices.TryAdd(list, true);
        return choices;
    }

    private HashSet<Guid> ReadIdSet(string sql) {
        var ids = new HashSet<Guid>();
        Rows(sql, s => {
            if (Identity(s, 0) is { } id) ids.Add(id);
        });
        return ids;
    }

    private Dictionary<Guid, FilterListScope> ReadFilterListScopes() {
        var scopes = new Dictionary<Guid, FilterListScope>();
        Rows("SELECT id, reach, sites FROM device_filter_list_scope", s => {
            if (Identity(s, 0) is { } id && FilterListReach.Named(Text(s, 1)) is { } reach)
                scopes[id] = new(reach, Text(s, 2).Split(',', StringSplitOptions.RemoveEmptyEntries));
        });
        return scopes;
    }

    private List<SiteContentBlocking> ReadBlockingSites() {
        var sites = new List<SiteContentBlocking>();
        Rows("SELECT space, scheme, host, port FROM device_blocking_site ORDER BY position", s => {
            if (Identity(s, 0) is not { } space) return;
            var origin = new SiteOrigin(Text(s, 1), Text(s, 2), Sqlite.sqlite3_column_int(s, 3));
            if (origin.IsValid) sites.Add(new(space, origin));
        });
        return sites;
    }

    private List<CustomFilterList> ReadCustomFilterLists() {
        var lists = new List<CustomFilterList>();
        const string query = "SELECT list.id, url, is_on, name, summary, category FROM device_custom_filter_list AS list "
            + "LEFT JOIN device_custom_filter_list_info AS info ON info.id = list.id ORDER BY position";
        Rows(query, s => {
            string? Optional(int column) => Text(s, column) is { Length: > 0 } text ? text : null;
            if (Identity(s, 0) is { } id)
                lists.Add(new(id, Optional(1), Bool(s, 2), Optional(3), Optional(4),
                    FilterListGroup.Named(Optional(5)) ?? FilterListGroup.Custom));
        });
        return lists;
    }

    private Dictionary<Guid, PaletteMemory> ReadPaletteMemories() {
        var memories = new Dictionary<Guid, PaletteMemory>();
        Rows("SELECT space, document FROM device_palette", s => {
            if (Identity(s, 0) is { } space && PaletteMemoryDocument.Read(Text(s, 1)) is { } memory)
                memories[space] = memory;
        });
        return memories;
    }

    private List<SavedWindow> ReadWindows() {
        var windows = new Dictionary<Guid, (Guid ShownSpace, long Used)>();
        var tabs = new Dictionary<Guid, List<ShownTab>>();
        var shares = new Dictionary<Guid, Dictionary<Guid, List<double>>>();
        Rows("SELECT id, shown_space, used FROM device_window", s => {
            if (Identity(s, 0) is { } id && Identity(s, 1) is { } shown)
                windows[id] = (shown, Sqlite.sqlite3_column_int64(s, 2));
        });
        Rows("SELECT window, space, tab FROM device_window_tab", s => {
            if (Identity(s, 0) is not { } window || Identity(s, 1) is not { } space) return;
            if (!tabs.TryGetValue(window, out var list)) tabs[window] = list = [];
            list.Add(new(space, Sqlite.ColumnIsNull(s, 2) ? null : Identity(s, 2)));
        });
        Rows("SELECT window, split_group, share FROM device_window_split ORDER BY window, split_group, position", s => {
            if (Identity(s, 0) is not { } window || Identity(s, 1) is not { } group) return;
            if (!shares.TryGetValue(window, out var byGroup)) shares[window] = byGroup = [];
            if (!byGroup.TryGetValue(group, out var values)) byGroup[group] = values = [];
            values.Add(Sqlite.sqlite3_column_double(s, 2));
        });
        return [.. windows.Select(window => new SavedWindow(window.Key, window.Value.ShownSpace,
            tabs.TryGetValue(window.Key, out var windowTabs) ? [.. windowTabs] : [],
            shares.TryGetValue(window.Key, out var windowShares)
                ? [.. windowShares.Select(group => new SplitColumnShares(group.Key, [.. group.Value]))] : [],
            window.Value.Used)).OrderBy(record => record.Used)];
    }

    private List<Guid> ReadReopening() {
        var windows = new List<Guid>();
        Rows("SELECT id FROM device_window_reopen ORDER BY position", s => {
            if (Identity(s, 0) is { } id) windows.Add(id);
        });
        return windows;
    }

    private List<SitePermissionRecord> ReadSitePermissions() {
        var records = new List<SitePermissionRecord>();
        Rows("SELECT id, space, scheme, host, port, permission, detail, decision, modified_at FROM device_site_permission "
            + "ORDER BY position", s => {
                if (Identity(s, 0) is not { } id || Identity(s, 1) is not { } space
                    || SitePermission.Named(Text(s, 5)) is not { } permission
                    || SitePermissionDecision.Named(Text(s, 7)) is not { } decision) return;
                records.Add(new(id, space, new SiteOrigin(Text(s, 2), Text(s, 3), Sqlite.sqlite3_column_int(s, 4)),
                    permission, Sqlite.ColumnIsNull(s, 6) ? null : Text(s, 6), decision, Sqlite.sqlite3_column_double(s, 8)));
            });
        return records;
    }

    private List<TabGroupRecord> ReadTabGroups() {
        var groups = new List<TabGroupRecord>();
        Rows("SELECT id, space, engine, title, color FROM device_tab_group ORDER BY position", s => {
            if (Identity(s, 0) is { } id && Identity(s, 1) is { } space
                && EngineKind.Named(Text(s, 2)) is { } engine && TabGroupColor.Named(Text(s, 4)) is { } color)
                groups.Add(new(id, space, engine, Text(s, 3), color));
        });
        return groups;
    }

    private List<SiteEngineChoice> ReadSiteEngines() {
        var choices = new List<SiteEngineChoice>();
        Rows("SELECT scheme, host, port, engine FROM device_site_engine ORDER BY position", s => {
            if (EngineKind.Named(Text(s, 3)) is not { } engine) return;
            var origin = new SiteOrigin(Text(s, 0), Text(s, 1), Sqlite.sqlite3_column_int(s, 2));
            if (origin.IsValid) choices.Add(new(null, origin, engine));
        });
        return choices;
    }

    private List<SiteZoomChoice> ReadSiteZoom() {
        var choices = new List<SiteZoomChoice>();
        Rows("SELECT profile, host, factor FROM device_site_zoom ORDER BY position", s => {
            string host = Text(s, 1);
            double factor = Sqlite.sqlite3_column_double(s, 2);
            if (Identity(s, 0) is { } profile && host.Length is > 0 and <= SiteOrigin.MaximumHostLength
                && host == host.ToLowerInvariant().TrimEnd('.') && Uri.CheckHostName(host.Trim('[', ']')) != UriHostNameType.Unknown
                && SiteZoomLedger.Allows(factor))
                choices.Add(new(profile, host, factor));
        });
        return choices;
    }

    private ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>> ReadPrivacyReport() {
        var days = new Dictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>.Builder>();
        Rows("SELECT profile, day, website, tracker, requests FROM device_privacy_report", s => {
            var pair = new PrivacyReportPair(Text(s, 2), Text(s, 3));
            long requests = Sqlite.sqlite3_column_int64(s, 4);
            if (Identity(s, 0) is not { } profile || pair.Website.Length == 0 || pair.Tracker.Length == 0
                || requests is <= 0 or > int.MaxValue) return;
            var day = new PrivacyReportDay(profile, (int)Sqlite.sqlite3_column_int64(s, 1));
            if (!days.TryGetValue(day, out var pairs)) days[day] = pairs = ImmutableDictionary.CreateBuilder<PrivacyReportPair, int>();
            pairs[pair] = (int)requests;
        });
        return days.ToImmutableDictionary(day => day.Key, day => day.Value.ToImmutable());
    }

    private Dictionary<Guid, ExtensionLibrary> ReadExtensions() {
        var libraries = new Dictionary<Guid, ExtensionLibrary>();
        Rows("SELECT profile, document FROM device_extensions", s => {
            if (Identity(s, 0) is { } profile && ExtensionLibraryDocument.Read(Text(s, 1)) is { } library)
                libraries[profile] = library;
        });
        return libraries;
    }

    private ShortcutOverrides ReadShortcuts() {
        var choices = new List<KeyValuePair<string, ShortcutChord?>>();
        Rows("SELECT command, key, special, modifiers FROM device_shortcut ORDER BY command", s => {
            string command = Text(s, 0);
            if (Sqlite.ColumnIsNull(s, 1)) {
                choices.Add(new(command, null));
                return;
            }
            string key = Text(s, 1);
            int modifiers = Sqlite.sqlite3_column_int(s, 3);
            bool special = Bool(s, 2);
            if (special ? ShortcutSpecialKey.Named(key) is null : key.Length is 0 or > ShortcutChord.MaximumCharacterLength) return;
            choices.Add(new(command, special ? ShortcutChord.Special(key, modifiers) : ShortcutChord.Character(key, modifiers)));
        });
        var preferences = new List<KeyValuePair<string, ShortcutPreference>>();
        Rows("SELECT command, preference FROM device_shortcut_preference ORDER BY command", s => {
            if (ShortcutPreference.Named(Text(s, 1)) is { } preference) preferences.Add(new(Text(s, 0), preference));
        });
        return ShortcutOverrides.Restore(choices, preferences);
    }

    private LinkPreferences ReadLinks() {
        var links = LinkPreferences.Default;
        Rows("SELECT destination, destination_space, peek_modifier, archive_policy FROM device_link", s => links = links with {
            Destination = ExternalLinkDestination.Named(Text(s, 0)) ?? links.Destination,
            DestinationSpaceId = Identity(s, 1),
            PeekModifier = LinkPeekModifier.Named(Text(s, 2)) ?? links.PeekModifier,
            ArchivePolicy = QuickWindowArchivePolicy.Named(Text(s, 3)) ?? links.ArchivePolicy
        });
        Rows("SELECT name, is_on FROM device_link_behavior", s => {
            if (LinkBehavior.Named(Text(s, 0)) is { } behavior) links = behavior.Setting(links, Bool(s, 1));
        });
        var routes = new List<LinkRoute>();
        // A release without the opt-in can still edit routes. Only retain consent for the rule as it was approved.
        Rows("SELECT route.id, route.enabled, route.match, route.pattern, route.space, opted.id IS NOT NULL "
            + "FROM device_link_route route LEFT JOIN device_link_internal_consent opted ON opted.id = route.id "
            + "AND opted.enabled = route.enabled AND opted.match = route.match AND opted.pattern = route.pattern AND opted.space = route.space "
            + "ORDER BY route.position", s => {
                if (Identity(s, 0) is { } id && LinkRouteMatch.Named(Text(s, 2)) is { } match && Identity(s, 4) is { } space)
                    routes.Add(new(id, Bool(s, 1), match, Text(s, 3), space, IncludesInternalLinks: Bool(s, 5)));
            });
        var sites = new List<RememberedSite>();
        Rows("SELECT site, space FROM device_link_site ORDER BY position", s => {
            if (Identity(s, 1) is { } space) sites.Add(new(Text(s, 0), space));
        });
        return links with { Routes = routes, RememberedSites = sites };
    }

    private KeptSetupDraft? ReadSetupDraft() =>
        KeptSetupDraft.Read(ReadLast<string?>("SELECT document FROM device_setup_draft", null, s => Text(s, 0)));

    private HashSet<DeviceAdoption> ReadAdoptions() {
        var adoptions = new HashSet<DeviceAdoption>();
        foreach (string sql in new[] { "SELECT name FROM device_marker", "SELECT name FROM device_adoption" })
            Rows(sql, s => {
                if (DeviceAdoption.Marked(Text(s, 0)) is { } adoption) adoptions.Add(adoption);
            });
        return adoptions;
    }

    /// Writes `records` over what the device store holds, rewriting only the
    /// parts that differ from `written`, which the store holds now; with null,
    /// every part. The caller runs it inside a transaction.
    public void WriteDevice(DeviceRecords records, DeviceRecords? written) {
        foreach (var part in DevicePart.All) part.Write(this, records, written);
    }

    internal void WritePages(PagePreferences pages) =>
        WriteSingle("device_pages", "INSERT INTO device_pages(id, default_zoom, background_activity, high_frame_rate) VALUES(0,?,?,?)", s => {
            BindDouble(s, 1, pages.DefaultZoom);
            Bind(s, 2, pages.BackgroundActivity.Name);
            BindBool(s, 3, pages.AllowsHighFrameRate);
        });

    internal void WriteDownloads(IReadOnlyList<SpaceDownloadPreferences> downloads) {
        Execute("DELETE FROM device_space_download");
        InsertInOrder("INSERT INTO device_space_download(space, asks, folder_name, folder_token, position) VALUES(?,?,?,?,?)",
            downloads, (s, space, index) => {
                BindId(s, 1, space.SpaceId);
                BindBool(s, 2, space.AsksWhereToSave);
                Bind(s, 3, space.Folder?.Name);
                BindBlob(s, 4, space.Folder?.Token);
                BindInt(s, 5, index);
            });
    }

    internal void WriteSiteControlTopActions(IReadOnlyList<SiteControlAction> actions) {
        Execute("DELETE FROM device_site_control_action");
        InsertInOrder("INSERT INTO device_site_control_action(slot, action) VALUES(?,?)", actions, (s, action, index) => {
            BindInt(s, 1, index);
            Bind(s, 2, action.Name);
        });
    }

    internal void WriteSyncsWithICloud(bool syncs) =>
        WriteSingle("device_cloud_sync", "INSERT INTO device_cloud_sync(id, enabled) VALUES(0,?)", s => BindBool(s, 1, syncs));

    internal void WriteSearchCatalog(SearchCatalog? catalog) {
        Execute("DELETE FROM device_search_catalog");
        if (catalog is not null)
            Insert("INSERT INTO device_search_catalog(id, document) VALUES(0,?)", s => Bind(s, 1, SearchCatalogDocument.Write(catalog)));
    }

    internal void WritePaletteMemories(IReadOnlyDictionary<Guid, PaletteMemory> memories, IReadOnlyDictionary<Guid, PaletteMemory>? written) {
        if (written is null) Execute("DELETE FROM device_palette");
        else
            foreach (var gone in written.Keys)
                if (!memories.ContainsKey(gone)) Insert("DELETE FROM device_palette WHERE space = ?", s => BindId(s, 1, gone));
        foreach (var (space, memory) in memories) {
            if (written is not null && written.TryGetValue(space, out var kept) && ReferenceEquals(kept, memory)) continue;
            Insert("INSERT OR REPLACE INTO device_palette(space, document) VALUES(?,?)", s => {
                BindId(s, 1, space);
                Bind(s, 2, PaletteMemoryDocument.Write(memory));
            });
        }
    }

    internal void WriteSettingsSync(DeviceRecords records, DeviceRecords? written) {
        var (settings, before) = (records.SettingsLedger.Settings, written?.SettingsLedger.Settings);
        if (before is null) Execute("DELETE FROM device_synced_setting");
        else
            foreach (var gone in before.Keys)
                if (!settings.ContainsKey(gone)) Insert("DELETE FROM device_synced_setting WHERE id = ?", s => BindId(s, 1, gone));
        foreach (var (id, kept) in settings) {
            if (before is not null && before.TryGetValue(id, out var old) && ReferenceEquals(old, kept)) continue;
            Insert("INSERT OR REPLACE INTO device_synced_setting(id, document) VALUES(?,?)", s => {
                BindId(s, 1, id);
                Bind(s, 2, kept.Encoded());
            });
        }
        Execute("DELETE FROM device_sync_note");
        const string noteSql = "INSERT INTO device_sync_note(kind, value) VALUES(?,?)";
        foreach (var part in records.SyncPartsOff) Insert(noteSql, s => { Bind(s, 1, OffNote); Bind(s, 2, part.Name); });
        foreach (var piece in records.SettingsLedger.SentPieces) Insert(noteSql, s => { Bind(s, 1, SentNote); Bind(s, 2, piece.ToString("D")); });
        foreach (var area in records.SettingsLedger.Begun) Insert(noteSql, s => { Bind(s, 1, BegunNote); Bind(s, 2, area); });
    }

    internal void WriteTabGroups(IReadOnlyList<TabGroupRecord> groups) {
        Execute("DELETE FROM device_tab_group");
        InsertInOrder("INSERT INTO device_tab_group(id, space, engine, title, color, position) VALUES(?,?,?,?,?,?)",
            groups, (s, group, index) => {
                BindId(s, 1, group.Id);
                BindId(s, 2, group.SpaceId);
                Bind(s, 3, group.Engine.Name);
                Bind(s, 4, group.Title);
                Bind(s, 5, group.Color.Name);
                BindInt(s, 6, index);
            });
    }

    internal void WriteWindows(IReadOnlyList<SavedWindow> windows) {
        ClearTables("device_window", "device_window_tab", "device_window_split");
        foreach (var window in windows) {
            string windowId = Spelling(window.Id);
            Insert("INSERT INTO device_window(id, shown_space, used) VALUES(?,?,?)", s => {
                Bind(s, 1, windowId);
                BindId(s, 2, window.ShownSpaceId);
                BindInt(s, 3, window.Used);
            });
            foreach (var tab in window.Tabs)
                Insert("INSERT INTO device_window_tab(window, space, tab) VALUES(?,?,?)", s => {
                    Bind(s, 1, windowId);
                    BindId(s, 2, tab.SpaceId);
                    Bind(s, 3, tab.TabId is { } id ? Spelling(id) : null);
                });
            foreach (var group in window.Shares) {
                string groupId = Spelling(group.GroupId);
                for (int position = 0; position < group.Shares.Count; position++) {
                    int column = position;
                    Insert("INSERT INTO device_window_split(window, split_group, position, share) VALUES(?,?,?,?)", s => {
                        Bind(s, 1, windowId);
                        Bind(s, 2, groupId);
                        BindInt(s, 3, column);
                        BindDouble(s, 4, group.Shares[column]);
                    });
                }
            }
        }
    }

    internal void WriteReopening(IReadOnlyList<Guid> windows) {
        Execute("DELETE FROM device_window_reopen");
        InsertInOrder("INSERT INTO device_window_reopen(id, position) VALUES(?,?)", windows, (s, window, index) => {
            BindId(s, 1, window);
            BindInt(s, 2, index);
        });
    }

    internal void WriteSitePermissions(IReadOnlyList<SitePermissionRecord> records) {
        Execute("DELETE FROM device_site_permission");
        InsertInOrder("INSERT INTO device_site_permission(id, space, scheme, host, port, permission, detail, decision, modified_at, position) "
            + "VALUES(?,?,?,?,?,?,?,?,?,?)", records, (s, record, index) => {
                BindId(s, 1, record.Id);
                BindId(s, 2, record.Space);
                Bind(s, 3, record.Origin.Scheme);
                Bind(s, 4, record.Origin.Host);
                BindInt(s, 5, record.Origin.Port);
                Bind(s, 6, record.Permission.Name);
                Bind(s, 7, record.Detail);
                Bind(s, 8, record.Decision.Name);
                BindDouble(s, 9, record.ModifiedAt);
                BindInt(s, 10, index);
            });
    }

    internal void WriteDefaultEngine(EngineKind? engine) {
        Execute("DELETE FROM device_engine");
        if (engine is not null) Insert("INSERT INTO device_engine(id, engine) VALUES(0,?)", s => Bind(s, 1, engine.Name));
    }

    internal void WriteSiteEngines(IReadOnlyList<SiteEngineChoice> choices) {
        Execute("DELETE FROM device_site_engine");
        InsertInOrder("INSERT INTO device_site_engine(scheme, host, port, engine, position) VALUES(?,?,?,?,?)",
            choices, (s, choice, index) => {
                Bind(s, 1, choice.Origin.Scheme);
                Bind(s, 2, choice.Origin.Host);
                BindInt(s, 3, choice.Origin.Port);
                Bind(s, 4, choice.Engine.Name);
                BindInt(s, 5, index);
            });
    }

    internal void WriteAppearance(DeviceAppearance appearance) =>
        WriteSingle("device_appearance", "INSERT INTO device_appearance(id, document) VALUES(0,?)",
            s => Bind(s, 1, DeviceAppearanceDocument.Write(appearance, KeptAppearance())));

    internal void WriteSiteZoom(IReadOnlyList<SiteZoomChoice> choices) {
        Execute("DELETE FROM device_site_zoom");
        InsertInOrder("INSERT INTO device_site_zoom(profile, host, factor, position) VALUES(?,?,?,?)",
            choices, (s, choice, index) => {
                BindId(s, 1, choice.ProfileId);
                Bind(s, 2, choice.Host);
                BindDouble(s, 3, choice.Factor);
                BindInt(s, 4, index);
            });
    }

    internal void WritePrivacyReport(ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>> days,
        ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>>? written) {
        if (written is null) Execute("DELETE FROM device_privacy_report");
        else
            foreach (var (day, pairs) in written)
                if (!ReferenceEquals(days.GetValueOrDefault(day), pairs))
                    Insert("DELETE FROM device_privacy_report WHERE profile = ? AND day = ?", s => {
                        BindId(s, 1, day.ProfileId);
                        BindInt(s, 2, day.Day);
                    });
        foreach (var (day, pairs) in days) {
            if (ReferenceEquals(written?.GetValueOrDefault(day), pairs)) continue;
            string profile = Spelling(day.ProfileId);
            foreach (var (pair, requests) in pairs)
                Insert("INSERT INTO device_privacy_report(profile, day, website, tracker, requests) VALUES(?,?,?,?,?)", s => {
                    Bind(s, 1, profile);
                    BindInt(s, 2, day.Day);
                    Bind(s, 3, pair.Website);
                    Bind(s, 4, pair.Tracker);
                    BindInt(s, 5, requests);
                });
        }
    }

    internal void WriteExtensions(IReadOnlyDictionary<Guid, ExtensionLibrary> libraries) {
        Execute("DELETE FROM device_extensions");
        foreach (var (profile, library) in libraries)
            Insert("INSERT INTO device_extensions(profile, document) VALUES(?,?)", s => {
                BindId(s, 1, profile);
                Bind(s, 2, ExtensionLibraryDocument.Write(library));
            });
    }

    internal void WriteShortcuts(ShortcutOverrides shortcuts) {
        ClearTables("device_shortcut", "device_shortcut_preference");
        foreach (var (command, preference) in shortcuts.Preferences)
            Insert("INSERT INTO device_shortcut_preference(command, preference) VALUES(?,?)", s => {
                Bind(s, 1, command);
                Bind(s, 2, preference.Name);
            });
        foreach (var (command, chord) in shortcuts.Chords)
            Insert("INSERT INTO device_shortcut(command, key, special, modifiers) VALUES(?,?,?,?)", s => {
                Bind(s, 1, command);
                Bind(s, 2, chord?.Key);
                BindBool(s, 3, chord?.IsSpecial == true);
                BindInt(s, 4, chord?.Modifiers ?? 0);
            });
    }

    internal void WriteLinks(LinkPreferences links) {
        ClearTables("device_link", "device_link_behavior", "device_link_route", "device_link_internal_consent", "device_link_site");
        Insert("INSERT INTO device_link(id, destination, destination_space, peek_modifier, archive_policy) VALUES(0,?,?,?,?)", s => {
            Bind(s, 1, links.Destination.Name);
            Bind(s, 2, links.DestinationSpaceId is { } space ? Spelling(space) : null);
            Bind(s, 3, links.PeekModifier.Name);
            Bind(s, 4, links.ArchivePolicy.Name);
        });
        foreach (var behavior in LinkBehavior.All)
            Insert("INSERT INTO device_link_behavior(name, is_on) VALUES(?,?)", s => {
                Bind(s, 1, behavior.Name);
                BindBool(s, 2, behavior.IsOn(links));
            });
        InsertInOrder("INSERT INTO device_link_route(id, enabled, match, pattern, space, position) VALUES(?,?,?,?,?,?)",
            links.Routes, (s, route, index) => {
                BindId(s, 1, route.Id);
                BindBool(s, 2, route.IsEnabled);
                Bind(s, 3, route.Match.Name);
                Bind(s, 4, route.Pattern);
                BindId(s, 5, route.DestinationSpaceId);
                BindInt(s, 6, index);
            });
        foreach (var route in links.Routes) {
            if (!route.IncludesInternalLinks) continue;
            Insert("INSERT INTO device_link_internal_consent(id, enabled, match, pattern, space) VALUES(?,?,?,?,?)", s => {
                BindId(s, 1, route.Id);
                BindBool(s, 2, route.IsEnabled);
                Bind(s, 3, route.Match.Name);
                Bind(s, 4, route.Pattern);
                BindId(s, 5, route.DestinationSpaceId);
            });
        }
        InsertInOrder("INSERT INTO device_link_site(site, space, position) VALUES(?,?,?)",
            links.RememberedSites, (s, remembered, index) => {
                Bind(s, 1, remembered.Site);
                BindId(s, 2, remembered.SpaceId);
                BindInt(s, 3, index);
            });
    }

    internal void WriteSetupDraft(KeptSetupDraft? draft) {
        Execute("DELETE FROM device_setup_draft");
        if (draft is not null) Insert("INSERT INTO device_setup_draft(id, document) VALUES(0,?)", s => Bind(s, 1, draft.Document));
    }

    internal void WriteContentBlocking(bool? blocks, IReadOnlyDictionary<FilterList, bool> choices) {
        ClearTables("device_content_blocking", "device_filter_list");
        if (blocks is { } on) Insert("INSERT INTO device_content_blocking(id, level) VALUES(0,?)", s => Bind(s, 1, on ? OnLevel : OffLevel));
        foreach (var (list, isOn) in choices)
            Insert("INSERT INTO device_filter_list(name, is_on) VALUES(?,?)", s => {
                Bind(s, 1, list.Name);
                BindBool(s, 2, isOn);
            });
    }

    internal void WriteFilterUpdates(FilterUpdateSchedule schedule, IReadOnlySet<Guid> held) {
        WriteSingle("device_filter_schedule", "INSERT INTO device_filter_schedule(id, schedule) VALUES(0,?)", s => Bind(s, 1, schedule.Name));
        Execute("DELETE FROM device_filter_list_held");
        foreach (var id in held) Insert("INSERT INTO device_filter_list_held(id) VALUES(?)", s => BindId(s, 1, id));
    }

    internal void WriteFilterListScopes(IReadOnlyDictionary<Guid, FilterListScope> scopes) {
        Execute("DELETE FROM device_filter_list_scope");
        foreach (var (id, scope) in scopes)
            Insert("INSERT INTO device_filter_list_scope(id, reach, sites) VALUES(?,?,?)", s => {
                BindId(s, 1, id);
                Bind(s, 2, scope.Reach.Name);
                Bind(s, 3, string.Join(',', scope.Sites));
            });
    }

    internal void WriteBlockingSites(IReadOnlyList<SiteContentBlocking> sites) {
        Execute("DELETE FROM device_blocking_site");
        InsertInOrder("INSERT INTO device_blocking_site(space, scheme, host, port, position) VALUES(?,?,?,?,?)",
            sites, (s, site, index) => {
                BindId(s, 1, site.SpaceId);
                Bind(s, 2, site.Origin.Scheme);
                Bind(s, 3, site.Origin.Host);
                BindInt(s, 4, site.Origin.Port);
                BindInt(s, 5, index);
            });
    }

    internal void WriteCustomFilterLists(IReadOnlyList<CustomFilterList> lists) {
        ClearTables("device_custom_filter_list", "device_custom_filter_list_info");
        InsertInOrder("INSERT INTO device_custom_filter_list(id, url, is_on, position) VALUES(?,?,?,?)",
            lists, (s, list, index) => {
                BindId(s, 1, list.Id);
                Bind(s, 2, list.Url ?? "");
                BindBool(s, 3, list.IsOn);
                BindInt(s, 4, index);
            });
        foreach (var list in lists)
            Insert("INSERT INTO device_custom_filter_list_info(id, name, summary, category) VALUES(?,?,?,?)", s => {
                BindId(s, 1, list.Id);
                Bind(s, 2, list.Name ?? "");
                Bind(s, 3, list.Summary ?? "");
                Bind(s, 4, list.Group.Name);
            });
    }

    internal void WriteCustomFilters(string text) {
        Execute("DELETE FROM device_custom_filters");
        if (text.Length > 0) Insert("INSERT INTO device_custom_filters(id, text) VALUES(0,?)", s => Bind(s, 1, text));
    }

    internal void WriteReopeningPages(bool reopening) =>
        WriteSingle("device_launch", "INSERT INTO device_launch(id, reopening_pages) VALUES(0,?)", s => BindBool(s, 1, reopening));

    internal void WriteLaunchedRelease(string? version) {
        Execute("DELETE FROM device_release");
        if (version is not null) Insert("INSERT INTO device_release(id, version) VALUES(0,?)", s => Bind(s, 1, version));
    }

    internal void WriteSetupCompleted(bool completed) =>
        WriteSingle("device_setup", "INSERT INTO device_setup(id, completed) VALUES(0,?)", s => BindBool(s, 1, completed));

    /// Every adoption goes into `device_adoption`; the ones an older build
    /// knows also go into `device_marker`, which that build reads and rewrites.
    /// An adoption is never undone, so the markers are only ever added.
    internal void WriteAdoptions(IReadOnlySet<DeviceAdoption> adoptions) {
        foreach (var adoption in DeviceAdoption.All)
            if (adoptions.Contains(adoption)) MarkAdopted(adoption);
    }

    /// Records `adoption` as done. The caller runs it inside a transaction.
    public void MarkAdopted(DeviceAdoption adoption) {
        Insert("INSERT OR IGNORE INTO device_adoption(name) VALUES(?)", s => Bind(s, 1, adoption.Marker));
        if (adoption.OlderBuildsRead) Insert("INSERT OR IGNORE INTO device_marker(name) VALUES(?)", s => Bind(s, 1, adoption.Marker));
    }

    #endregion

    #region Actions - Cloud transport

    /// The cloud transport's state the device store keeps, or null while it
    /// keeps none.
    public CloudTransportRecord? ReadCloudTransport() => Query(
        "SELECT record_schema, requires_full_pull, awaits_account_decision, overwrites_cloud, engine_state FROM device_cloud_transport",
        s => {
            int result = Sqlite.sqlite3_step(s);
            if (result == Sqlite.Done) return null;
            if (result != Sqlite.Row) throw Failure(result);
            return new CloudTransportRecord(checked((int)Sqlite.sqlite3_column_int64(s, 0)),
                Sqlite.sqlite3_column_int64(s, 1) != 0, Sqlite.sqlite3_column_int64(s, 2) != 0,
                Sqlite.sqlite3_column_int64(s, 3) != 0, Sqlite.ColumnIsNull(s, 4) ? null : Sqlite.ColumnBlob(s, 4));
        });

    /// Writes `record` over the cloud transport's state. The caller runs it
    /// inside a transaction.
    public void WriteCloudTransport(CloudTransportRecord record) =>
        WriteSingle("device_cloud_transport",
            "INSERT INTO device_cloud_transport(id, record_schema, requires_full_pull, awaits_account_decision, overwrites_cloud, "
            + "engine_state) VALUES(0,?,?,?,?,?)", s => {
                BindInt(s, 1, record.RecordSchema);
                BindBool(s, 2, record.RequiresFullPull);
                BindBool(s, 3, record.AwaitsAccountDecision);
                BindBool(s, 4, record.OverwritesCloud);
                BindBlob(s, 5, record.EngineState);
            });

    /// Forgets every record's server fields when `clearing`, then keeps those
    /// of `updated` and forgets those of `removed`. The caller runs it inside
    /// a transaction.
    public void WriteCloudFields(bool clearing, IReadOnlyList<CloudRecordFields> updated, IReadOnlyList<string> removed) {
        if (clearing) Execute("DELETE FROM device_cloud_record");
        foreach (var name in removed) Insert("DELETE FROM device_cloud_record WHERE name=?", s => Bind(s, 1, name));
        foreach (var fields in updated)
            Insert("INSERT OR REPLACE INTO device_cloud_record(name, fields, schema_version) VALUES(?,?,?)", s => {
                Bind(s, 1, fields.RecordName);
                BindBlob(s, 2, fields.Fields);
                Checked(fields.SchemaVersion is { } schema ? Sqlite.sqlite3_bind_int64(s, 3, schema) : Sqlite.BindNull(s, 3));
            });
    }

    /// The server fields kept of `names`; a record kept without any is left
    /// out.
    public IReadOnlyList<CloudRecordFields> ReadCloudFields(IReadOnlyList<string> names) {
        var found = new List<CloudRecordFields>(names.Count);
        foreach (var name in names)
            Query("SELECT fields, schema_version FROM device_cloud_record WHERE name=?", s => {
                Bind(s, 1, name);
                int result = Sqlite.sqlite3_step(s);
                if (result == Sqlite.Done) return result;
                if (result != Sqlite.Row) throw Failure(result);
                found.Add(new(name, Sqlite.ColumnBlob(s, 0),
                    Sqlite.ColumnIsNull(s, 1) ? null : checked((int)Sqlite.sqlite3_column_int64(s, 1))));
                return result;
            });
        return found;
    }

    #endregion

    #region Actions - Backup

    /// Copies every committed page, WAL included, into a new standalone file
    /// at `destination` that has no sidecars.
    public void Backup(string destination) {
        using var target = Open(destination, Sqlite.OpenReadWrite | Sqlite.OpenCreate);
        nint backup = Sqlite.sqlite3_backup_init(target.handle, "main", handle, "main");
        if (backup == 0) throw target.Failure(Sqlite.sqlite3_extended_errcode(target.handle));
        int step = Sqlite.sqlite3_backup_step(backup, -1);
        int finished = Sqlite.sqlite3_backup_finish(backup);
        if (step != Sqlite.Done) throw target.Failure(step);
        if (finished != Sqlite.Ok) throw target.Failure(finished);
        target.Execute("PRAGMA journal_mode=DELETE");
    }

    #endregion

    #region Actions - Lifetime

    public void Dispose() {
        if (handle == 0) return;
        foreach (var statement in statements.Values) _ = Sqlite.sqlite3_finalize(statement);
        statements.Clear();
        Sqlite.sqlite3_close_v2(handle);
        handle = 0;
    }

    #endregion
}
