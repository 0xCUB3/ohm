using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// Immutable sync state. Copies share records until a semantic transition
/// replaces them; failed transitions never publish clocks, records or pending IDs.
public sealed class NativeSyncJournal {
    #region Types

    /// The journal's own members and the record categories its preferences
    /// name, as the stored journal spells them.
    internal static class Key {
        public const string SchemaVersion = "schemaVersion";
        public const string Preferences = "preferences";
        public const string Records = "records";
        public const string PendingRecordIds = "pendingRecordIDs";
        public const string SavedStructure = "savedStructure";
        public const string CurrentTabs = "currentTabs";
        public const string HistoryAndArchive = "historyAndArchive";
        public const string ExtensionSettings = "extensionSettings";
        /// What this device is called and the symbol that stands for it.
        public const string DeviceName = "deviceName";
        public const string DeviceSymbol = "deviceSymbol";
        /// The locked Spaces that opened freely before, so other devices hold them.
        public const string OpenedSpaces = "openedSpaces";
    }

    #endregion

    #region Static Variables

    public const int MaximumBytes = MessageLimitAttribute.SessionBytes;
    public const int MaximumRecords = 250_000;

    #endregion

    #region Variables

    private readonly JsonObject metadata;
    private readonly Dictionary<string, JsonObject> records;
    private readonly HashSet<string> pending;
    private readonly Lazy<byte[]> encoded;
    private readonly Lazy<HashSet<Guid>> locked;
    internal IEnumerable<JsonObject> Records => records.Values;
    internal JsonNode Preferences => metadata[Key.Preferences]!.DeepClone();
    /// This device, as the tabs open on it name it.
    internal SyncDevice Device => new(Id(metadata[SyncJournalRecord.Key.DeviceId]), metadata[Key.DeviceName]?.GetValue<string>() ?? "",
        metadata[Key.DeviceSymbol]?.GetValue<string>() ?? "");
    /// How many records wait to upload.
    internal int PendingCount => locked.Value.Count == 0 ? pending.Count : pending.Count(name => Leaves(new(records[name])));
    /// How many records the journal holds, tombstones included.
    internal int RecordCount => records.Count;

    #endregion

    #region Constructors

    public NativeSyncJournal(ReadOnlySpan<byte> bytes) : this(Parse(bytes)) { }

    /// The journal `source`, a stored journal parsed once, which it takes
    /// over: nothing else may hold it.
    internal NativeSyncJournal(JsonObject source) {
        if (SyncJson.Int(source[Key.SchemaVersion]!) != 1) throw new BrowserRuleException(BrowserRule.VersionMismatch);
        // Every member but the records, which the journal keeps by name.
        metadata = new JsonObject(source.Where(member => member.Key is not (Key.Records or Key.PendingRecordIds))
            .Select(member => KeyValuePair.Create(member.Key, member.Value?.DeepClone())));
        _ = Id(metadata[SyncJournalRecord.Key.DeviceId]);
        records = RecordMap(source[Key.Records]!.AsArray());
        pending = source[Key.PendingRecordIds]!.AsArray().Select(n => SyncJournalRecord.NameOf(n!)).ToHashSet(StringComparer.Ordinal);
        if (!pending.IsSubsetOf(records.Keys)) throw new BrowserRuleException(BrowserRule.InvalidSyncPending);
        ulong clock = SyncJson.ULong(metadata[SyncJournalRecord.Key.LogicalClock]!);
        foreach (var record in records.Values) clock = Math.Max(clock, new SyncJournalRecord(record).Clock);
        metadata[SyncJournalRecord.Key.LogicalClock] = clock;
        encoded = new(Encode, true);
        locked = new(LockedSpaces);
    }

    private NativeSyncJournal(JsonObject metadata, Dictionary<string, JsonObject> records, HashSet<string> pending) { this.metadata = metadata; this.records = records; this.pending = pending; encoded = new(Encode, true); locked = new(LockedSpaces); }

    /// The journal of a device that has staged nothing yet: no records, the
    /// clock at zero, and every record category synced.
    public static NativeSyncJournal Fresh(Guid deviceId) => new(new JsonObject {
        [Key.SchemaVersion] = 1,
        [SyncJournalRecord.Key.DeviceId] = deviceId.ToString("D").ToUpperInvariant(),
        [SyncJournalRecord.Key.LogicalClock] = 0,
        [Key.Preferences] = new JsonObject {
            [Key.SavedStructure] = true,
            [Key.CurrentTabs] = true,
            [Key.HistoryAndArchive] = true,
            [Key.ExtensionSettings] = true
        }
    }, new(StringComparer.Ordinal), new(StringComparer.Ordinal));

    #endregion

    #region Actions - Decoding

    private static JsonObject Parse(ReadOnlySpan<byte> bytes) {
        if (bytes.Length is 0 or > MaximumBytes) throw new BrowserRuleException(BrowserRule.SyncSizeLimit);
        return JsonNode.Parse(bytes, documentOptions: JsonDepth.Session.Options)!.AsObject();
    }

    private static Guid Id(JsonNode? node) => SyncJson.Identity(node);

    /// An archive reason this build does not know counts as a close, as the
    /// stored session reads it.
    private static ArchiveReason Known(string name) => ArchiveReason.Named(name) ?? ArchiveReason.Closed;

    private static JsonNode PayloadSpace(JsonObject payload) =>
        SyncPayloadType.Of(payload).SpaceIdentity(SyncPayload.ValueOf(payload));

    #endregion

    #region Actions - Journal updates

    /// The journal of a restored checkpoint, owned by a new device identity so
    /// it never reissues a version it issued after the checkpoint was taken.
    /// Its records, clock and pending uploads are unchanged.
    public NativeSyncJournal Recovered(Guid deviceId) {
        if (deviceId == Id(metadata[SyncJournalRecord.Key.DeviceId])) throw new ArgumentException("A recovered journal takes a new device identity.", nameof(deviceId));
        var fields = metadata.DeepClone().AsObject();
        fields[SyncJournalRecord.Key.DeviceId] = deviceId.ToString("D").ToUpperInvariant();
        return new(fields, new(records, StringComparer.Ordinal), new(pending, StringComparer.Ordinal));
    }

    /// The Space the record `name` names belongs to here, or null when the
    /// journal holds no such record.
    internal Guid? SpaceOf(string name) => records.TryGetValue(name, out var record) ? new SyncJournalRecord(record).SpaceId : null;

    /// The journal after staging `session`, a whole session in the stored
    /// format that nothing else holds, under this journal's preferences.
    /// Records it no longer holds are deleted, where their absence authorizes a
    /// deletion, for the reason `removals` names for them by record name, else
    /// for `reason`, but a folder `emptied` names is marked emptied instead;
    /// `now` in seconds since 2001 dates the tombstones and the marks.
    internal NativeSyncJournal Stage(JsonObject session, SyncDeletionReason reason, double now,
        IReadOnlyDictionary<string, SyncDeletionReason>? removals = null, IReadOnlySet<string>? emptied = null) {
        var archiveReasons = NativeSyncProjection.Items(session, StoredSessionCodec.Key.Spaces)
            .SelectMany(space => NativeSyncProjection.Items(space!, StoredSessionCodec.Key.ArchivedTabs))
            .ToDictionary(archived => Id(archived![StoredSessionCodec.Key.Tab]![StoredSessionCodec.Key.Id]),
                archived => Known(NativeSyncProjection.ArchiveReasonName(archived!)));
        return Stage(NativeSyncProjection.Project(session, Preferences, records.Values, Device), archiveReasons, Cleaning(session), reason, now,
            removals, emptied);
    }

    /// The journal after staging `payloads`, everything a session holds that
    /// syncs, as `Stage(session:)` does: `archiveReasons` says why each archived
    /// tab was archived, and a record of a Space in `cleaning`, whose deletion
    /// is under way on this device, is left as it is.
    ///
    /// A folder an edit emptied keeps its record, marked emptied, so a device
    /// that still holds a tab in it keeps it. Since a device leaves a group or
    /// a marked folder out of its session while it holds nothing, absence alone
    /// never deletes one: only an edit that removed it does.
    internal NativeSyncJournal Stage(JsonArray payloads, IReadOnlyDictionary<Guid, ArchiveReason> archiveReasons,
        IReadOnlySet<Guid> cleaning, SyncDeletionReason reason, double now, IReadOnlyDictionary<string, SyncDeletionReason>? removals = null,
        IReadOnlySet<string>? emptied = null) {
        var draft = new Draft(this);
        var desired = draft.Desired(payloads, cleaning);
        CarryMarks(desired, draft.Records, now);
        // Parent evidence is from the accepted journal before staging.
        var accepted = records.Values.Select(r => new SyncJournalRecord(r)).ToArray();
        var spaces = accepted.Where(r => r.KindName == SyncRecordKind.Space.Name).Select(r => r.SpaceId).ToHashSet();
        var folders = accepted.Where(r => r.KindName == SyncRecordKind.Folder.Name).ToDictionary(r => r.Id);
        foreach (var (name, payload) in desired.OrderBy(p => p.Key, StringComparer.Ordinal)) {
            if (draft.Records.TryGetValue(name, out var existing)
                && NativeSyncEvaluator.Equivalent(new SyncJournalRecord(existing).Payload, payload)) continue;
            draft.Records[name] = draft.Save(payload);
            draft.Pending.Add(name);
        }
        List<(string Name, JsonObject Updated)>? updates = null;
        foreach (var (name, json) in draft.Records) {
            var record = new SyncJournalRecord(json);
            if (cleaning.Contains(record.SpaceId)) continue;
            if (record.Payload is not { } payload) continue;
            var type = SyncPayloadType.Of(payload);
            var value = SyncPayload.ValueOf(payload);
            if (!type.SyncsUnder(Preferences, value) || desired.ContainsKey(name) || IsOpenElsewhere(type, value)) continue;
            SyncDeletionReason? deletion;
            if (!type.IsPortable(value)) deletion = SyncDeletionReason.Superseded;
            else {
                if (!spaces.Contains(record.SpaceId) || !AncestryArrived(type.ParentFolder(value), folders)) continue;
                var spaceStays = desired.ContainsKey(SyncRecordKind.Space.RecordName(record.SpaceId));
                var removal = removals?.GetValueOrDefault(name);
                if (spaceStays && emptied?.Contains(name) == true && type.Emptied(payload, now) is { } marked) {
                    if (NativeSyncEvaluator.Equivalent(payload, marked)) continue;
                    (updates ??= []).Add((name, draft.Save(marked)));
                    continue;
                }
                if (spaceStays && removal is null && type.HidesWhenEmpty(value)) continue;
                // A tab that left the archive because it is open again was not deleted, whatever the edit that opened it.
                deletion = type == SyncPayloadType.Archive && desired.ContainsKey(SyncRecordKind.Tab.RecordName(record.Id)) ? SyncDeletionReason.Superseded
                    : type.DeletionReason(value, archiveReasons.GetValueOrDefault(record.Id), spaceStays, removal ?? reason);
            }
            if (deletion is null) continue;
            (updates ??= []).Add((name, draft.Delete(json, deletion, now)));
        }
        if (updates is not null)
            foreach (var (name, updated) in updates) {
                draft.Records[name] = updated;
                draft.Pending.Add(name);
            }
        return draft.Finish();
    }

    /// The journal after merging `incoming`, records in the journal's form:
    /// a record it lacks is taken, and one it holds resolves with the local
    /// copy. A version names one content on every device and never goes back:
    /// a resolution that is neither side's, or that won over a later version,
    /// is written as a new version, so a device that holds either side takes
    /// it. One that is not the incoming copy waits to upload. When
    /// `markPending` is true (peer-to-peer sync outside iCloud), records taken
    /// or updated from the peer also wait to upload to iCloud if enabled.
    internal NativeSyncJournal Merge(JsonArray incoming, bool markPending = false) {
        var draft = new Draft(this);
        foreach (var (name, remote) in draft.Arrive(incoming)) {
            if (!draft.Records.TryGetValue(name, out var local)) {
                draft.Records[name] = remote;
                if (markPending) draft.Pending.Add(name);
                continue;
            }
            var resolved = NativeSyncEvaluator.Resolve(local, remote);
            var (own, other) = (new SyncJournalRecord(local).Version, new SyncJournalRecord(remote).Version);
            if (!NativeSyncEvaluator.Equivalent(resolved, own.CompareTo(other) < 0 ? remote : local)) draft.Restamp(resolved);
            draft.Records[name] = resolved;
            // An acknowledged local winner does not become pending merely
            // because a fetch races an older server version.
            if (!NativeSyncEvaluator.Equivalent(resolved, local)
                && (markPending || !NativeSyncEvaluator.Equivalent(resolved, remote))) draft.Pending.Add(name);
        }
        return draft.Finish();
    }

    /// The journal that holds exactly `incoming`, records in the journal's
    /// form, with nothing waiting to upload.
    internal NativeSyncJournal Replace(JsonArray incoming) {
        var draft = new Draft(this);
        draft.Records = draft.Arrive(incoming);
        draft.Pending.Clear();
        return draft.Finish();
    }

    /// The journal after rebasing above `cloud`, records the cloud holds, from
    /// `session`, a whole session in the stored format that nothing else holds:
    /// each record is written above the cloud's and waits to upload. A record
    /// the session no longer holds is deleted for the reason `removals` names
    /// for it, else as superseded; `now` in seconds since 2001 dates the
    /// tombstones.
    internal NativeSyncJournal Overwrite(JsonObject session, JsonArray cloud, double now,
        IReadOnlyDictionary<string, SyncDeletionReason>? removals = null) {
        var draft = new Draft(this);
        foreach (var (name, remote) in draft.Arrive(cloud)) draft.Records[name] = remote;
        var cleaning = Cleaning(session);
        var desired = draft.Desired(NativeSyncProjection.Project(session, Preferences, records.Values, Device), cleaning);
        draft.Pending.Clear();
        foreach (string name in draft.Records.Keys.Union(desired.Keys).Order(StringComparer.Ordinal).ToArray()) {
            if (draft.Records.TryGetValue(name, out var held) && cleaning.Contains(new SyncJournalRecord(held).SpaceId)) continue;
            if (desired.TryGetValue(name, out var payload)) draft.Records[name] = draft.Save(payload);
            else {
                if (new SyncJournalRecord(draft.Records[name]).Payload is { } old && SyncPayloadType.Of(old) is var type
                    && (!type.SyncsUnder(Preferences, SyncPayload.ValueOf(old)) || IsOpenElsewhere(type, SyncPayload.ValueOf(old)))) continue;
                draft.Records[name] = draft.Delete(draft.Records[name], removals?.GetValueOrDefault(name) ?? SyncDeletionReason.Superseded, now);
            }
            draft.Pending.Add(name);
        }
        return draft.Finish();
    }

    /// Carries each folder's emptied and held dates from the record it
    /// replaces into the copy `desired` writes, since the session keeps
    /// neither. A folder that stands emptied while it holds a tab that syncs is
    /// held again as of `now`, so it shows on every device. One this device
    /// shows only for a tab of its own that never syncs, such as a Start Page,
    /// stays emptied, so every other device goes on leaving it out. `held` are
    /// the records the journal holds; `now` is in seconds since 2001.
    private void CarryMarks(Dictionary<string, JsonObject> desired, IReadOnlyDictionary<string, JsonObject> held, double now) {
        // Only the dates are read, so a record an earlier build stored, which
        // the strict reader may refuse, never stops a stage.
        static (double? Emptied, double? Held) Dates(JsonObject? record) {
            if (record is null || new SyncJournalRecord(record).Payload is not { } payload || SyncPayloadType.Of(payload) != SyncPayloadType.Folder)
                return (null, null);
            var value = SyncPayload.ValueOf(payload);
            return (NativeSyncEvaluator.Date(value, SyncPayload.Key.EmptiedAt), NativeSyncEvaluator.Date(value, SyncPayload.Key.HeldAt));
        }
        var dated = desired.Where(item => SyncPayloadType.Of(item.Value) == SyncPayloadType.Folder)
            .Select(item => (Name: item.Key, Dates: Dates(held.GetValueOrDefault(item.Key))))
            .Where(item => item.Dates is not (null, null)).ToArray();
        if (dated.Length == 0) return;
        var parents = desired.Values.Where(payload => SyncPayloadType.Of(payload) == SyncPayloadType.Folder).Select(SyncPayload.ValueOf)
            .ToDictionary(value => Id(value[StoredSessionCodec.Key.Id]), value => SyncPayloadType.Folder.ParentFolder(value) is { } parent ? Id(parent) : (Guid?)null);
        HashSet<Guid> holding = [];
        foreach (var payload in desired.Values) {
            var (type, value) = (SyncPayloadType.Of(payload), SyncPayload.ValueOf(payload));
            if (type != SyncPayloadType.Tab || !type.IsPortable(value) || !type.SyncsUnder(Preferences, value)) continue;
            for (var next = type.ParentFolder(value) is { } folder ? Id(folder) : (Guid?)null; next is { } id && holding.Add(id);
                next = parents.GetValueOrDefault(id)) { }
        }
        foreach (var (name, (emptied, heldAt)) in dated) {
            var carried = desired[name].DeepClone().AsObject();
            var value = SyncPayload.ValueOf(carried);
            var lastHeld = heldAt;
            if (FolderPayload.StandsEmptied(emptied, heldAt) && holding.Contains(Id(value[StoredSessionCodec.Key.Id])))
                lastHeld = Math.Max(now, emptied!.Value + 0.001);
            if (emptied is { } went) value[SyncPayload.Key.EmptiedAt] = went;
            if (lastHeld is { } kept) value[SyncPayload.Key.HeldAt] = kept;
            desired[name] = carried;
        }
    }

    /// The Spaces `session` is deleting on this device. Pending cleanup is
    /// local recovery state: it neither edits their records nor revives an
    /// incoming deletion of them.
    private static HashSet<Guid> Cleaning(JsonObject session) =>
        (session["spaceDeletions"] as JsonArray ?? []).Select(deletion => Id(deletion![StoredSessionCodec.Key.SpaceId])).ToHashSet();

    /// Whether every folder above `parent`, the folder a record sits in, is
    /// one of `folders` and holds a folder, so its absence is evidence.
    private static bool AncestryArrived(JsonNode? parent, Dictionary<Guid, SyncJournalRecord> folders) {
        var next = parent;
        var seen = new HashSet<Guid>();
        while (next is not null) {
            var id = Id(next);
            if (!folders.TryGetValue(id, out var record)) return false;
            if (!seen.Add(id)) return true; // Materialization rejects cycles.
            if (record.Payload is not { } folder) return false;
            next = SyncPayload.ValueOf(folder)[StoredSessionCodec.Key.ParentId];
        }
        return true;
    }

    #endregion

    #region Actions - Open tabs

    /// Whether `value` is a tab open on another device, which this one never
    /// holds, so its absence here says nothing.
    private bool IsOpenElsewhere(SyncPayloadType type, JsonObject value) =>
        type == SyncPayloadType.Tab && TabPayload.Owner(value) is { } owner && owner != Device.Id;

    /// The journal of this device once it is called `name`, with the symbol
    /// that stands for it, or itself when it is already.
    internal NativeSyncJournal Named(string name, string symbol) {
        if (Device is { } device && device.Name == name && device.Symbol == symbol) return this;
        var fields = metadata.DeepClone().AsObject();
        fields[Key.DeviceName] = name;
        fields[Key.DeviceSymbol] = symbol;
        return new(fields, records, pending);
    }

    /// The tabs open on other devices, each with when it was last used, but
    /// none in a Space `shown` leaves out.
    internal IEnumerable<TabPayload> TabsElsewhere(IReadOnlySet<Guid> shown) => records.Values.Select(json => new SyncJournalRecord(json))
        .Where(record => record.KindName == SyncRecordKind.Tab.Name && record.Payload is { } payload && shown.Contains(record.SpaceId)
            && IsOpenElsewhere(SyncPayloadType.Tab, SyncPayload.ValueOf(payload)))
        .Select(record => (TabPayload)SyncSessionRecord.Read(record.Json).Payload!);

    /// The records that close the tab `id`, open on another device, at `now`,
    /// as that device closes one: its archive entry, and its tombstone. None
    /// when it is not open elsewhere.
    internal IReadOnlyList<SyncRecord> Closing(Guid id, DateTimeOffset now) {
        string name = SyncRecordKind.Tab.RecordName(id);
        if (!records.TryGetValue(name, out var open) || new SyncJournalRecord(open).Payload is not { } payload
            || !IsOpenElsewhere(SyncPayloadType.Of(payload), SyncPayload.ValueOf(payload))) return [];
        var tab = SyncPayload.ValueOf(payload).DeepClone().AsObject();
        foreach (var member in new[] { SyncPayload.Key.OpenOn, StoredSessionCodec.Key.FolderId, StoredSessionCodec.Key.SplitGroupId,
            StoredSessionCodec.Key.SavedUrl }) tab.Remove(member);
        double at = StoredSessionCodec.Seconds(now);
        var draft = new Draft(this);
        draft.Records[name] = draft.Delete(open, SyncDeletionReason.Superseded, at);
        var archived = SyncPayload.Envelope(SyncRecordKind.Archive, new JsonObject {
            [StoredSessionCodec.Key.Tab] = tab,
            [StoredSessionCodec.Key.ArchivedAt] = at,
            [StoredSessionCodec.Key.Reason] = ArchiveReason.Closed.Name
        });
        draft.Records[SyncRecordKind.Archive.RecordName(id)] = draft.Save(archived);
        var closed = draft.Finish();
        return [.. new[] { SyncRecordKind.Archive, SyncRecordKind.Tab }.Select(kind => closed.Uploading(new(kind, id))).OfType<SyncRecord>()];
    }

    #endregion

    #region Actions - Locked Spaces

    /// Whether `record` may leave this device. What a locked Space holds never
    /// does. The Space itself, its name, its lock and its deletion, does once
    /// it opened freely, since the other devices hold it and lock it too.
    private bool Leaves(SyncJournalRecord record) => !locked.Value.Contains(record.SpaceId)
        || record.KindName == SyncRecordKind.Space.Name && Opened(metadata).Contains(record.SpaceId);

    /// Whether a linked device may write `record` here: never into a Space
    /// locked here, nor take a record out of one.
    internal bool TakesFromPeer(SyncRecord record) => record.Kind == SyncRecordKind.Space || !locked.Value.Contains(record.SpaceId)
        && !(SpaceOf(record.Kind.RecordName(record.Id)) is { } held && locked.Value.Contains(held));

    private HashSet<Guid> LockedSpaces() => [.. SpaceRecords(records).Where(space => !OpensFreely(space)).Select(space => space.SpaceId)];

    private static IEnumerable<SyncJournalRecord> SpaceRecords(Dictionary<string, JsonObject> records) => records
        .Where(record => record.Key.StartsWith(SyncRecordKind.Space.RecordPrefix, StringComparison.Ordinal)).Select(record => new SyncJournalRecord(record.Value));

    private static bool OpensFreely(SyncJournalRecord space) => space.Payload is not { } payload
        || SyncPayload.ValueOf(payload)[StoredSessionCodec.Key.AccessPolicy]?.GetValue<string>() is null or "open";

    private static HashSet<Guid> Opened(JsonObject metadata) => [.. (metadata[Key.OpenedSpaces] as JsonArray ?? []).Select(id => Id(id))];

    #endregion

    #region Actions - Uploads

    /// The records that wait to upload, in the order of their names.
    internal IReadOnlyList<SyncRecordReference> PendingReferences() => [.. pending.Order(StringComparer.Ordinal)
        .Select(name => new SyncJournalRecord(records[name])).Where(Leaves).Select(record => record.Reference)];

    /// What this device offers a linked one: every record that may leave it,
    /// by version, without what it holds.
    internal IReadOnlyList<SyncManifestEntry> Manifest() => [.. records.Values.Select(json => new SyncJournalRecord(json)).Where(Leaves)
        .Select(record => new SyncManifestEntry(record.Reference, record.SpaceId, record.Version, record.IsTombstone))];

    /// Every record of the kinds `takes` that may leave this device.
    internal IEnumerable<SyncRecord> UploadingKinds(Func<SyncRecordKind, bool> takes) => records.Values.Select(json => new SyncJournalRecord(json).Reference)
        .Where(record => takes(record.Kind)).Select(Uploading).OfType<SyncRecord>();

    /// Whether the journal holds the record `reference` names.
    internal bool Holds(SyncRecordReference reference) => records.ContainsKey(reference.Kind.RecordName(reference.Id));

    /// The record `reference` names as the cloud transport uploads it, its
    /// body in the CloudKit form at the schema it needs, or null when the
    /// journal holds no such record or holds one this device does not send:
    /// one no client reads, or one naming an address it cannot spell as every
    /// client parses it.
    internal SyncRecord? Uploading(SyncRecordReference reference) {
        if (!records.TryGetValue(reference.Kind.RecordName(reference.Id), out var json)) return null;
        var record = new SyncJournalRecord(json);
        if (!Leaves(record)) return null;
        try {
            var body = SyncRecordBody.Read(record.Body, record.IsTombstone, SyncPayloadForm.Journal);
            body.RequireSendable(reference.Kind, reference.Id, record.SpaceId);
            return new(reference.Kind, reference.Id, record.SpaceId, record.Version, body.Schema, body.Bytes(SyncPayloadForm.Cloud),
                record.IsTombstone);
        } catch (UnreadableSyncPayloadException) {
            return null;
        }
    }

    /// The journal once the cloud saved `uploaded`: each record it holds at
    /// exactly the version the cloud saved no longer waits to upload. A record
    /// written again since, or no longer held, is left as it is. The records
    /// themselves do not change.
    internal NativeSyncJournal Acknowledge(IReadOnlyList<UploadedRecord> uploaded) {
        var queued = new HashSet<string>(pending, StringComparer.Ordinal);
        foreach (var upload in uploaded) {
            string name = upload.Record.Kind.RecordName(upload.Record.Id);
            if (records.TryGetValue(name, out var record) && new SyncJournalRecord(record).Version == upload.Version) queued.Remove(name);
        }
        return new(metadata.DeepClone().AsObject(), records, queued);
    }

    /// How this journal compares with `cloud`, every record the cloud holds;
    /// see `CloudContentComparison`. A journal that `holdsNothing` counts as
    /// empty. A cloud record this build cannot read is left out, as the
    /// transport leaves it out of everything else.
    ///
    /// Both sides compare in the CloudKit form. The cloud holds each date as
    /// the seconds since 1970 some client computed from its journal's seconds
    /// since 2001, so converting this device's dates the same way reproduces
    /// the cloud's to the bit when the content is the same: a date this device
    /// uploaded converts with the same arithmetic, and one it downloaded
    /// converts back exactly. Comparing in the journal's form would see the
    /// last bit of a converted date differ where nothing did.
    internal CloudContentComparison Comparing(IReadOnlyList<SyncRecord> cloud, bool holdsNothing, IReadOnlySet<SyncPart> off) {
        IReadOnlyDictionary<string, JsonObject> device = holdsNothing ? new Dictionary<string, JsonObject>()
            : records.Where(record => new SyncJournalRecord(record.Value) is var held && Leaves(held) && !off.Contains(SyncPart.Of(held.Reference.Kind)))
                .ToDictionary(StringComparer.Ordinal);
        var arrived = new Dictionary<string, (Guid Space, bool IsTombstone, JsonNode Body)>(StringComparer.Ordinal);
        foreach (var record in cloud.Where(record => !off.Contains(SyncPart.Of(record.Kind)))) {
            if (record.Schema is < 1 or > SyncRecordBody.NewestSchema) continue;
            try {
                var body = SyncRecordBody.Read(record.Body, record.IsTombstone, SyncPayloadForm.Cloud);
                body.RequireRecord(record.Kind, record.Id, record.SpaceId);
                arrived[record.Kind.RecordName(record.Id)] = (record.SpaceId, record.IsTombstone, body.Write(SyncPayloadForm.Cloud));
            } catch (UnreadableSyncPayloadException) {
                // Left out; see the summary.
            }
        }
        bool matches = arrived.Count == device.Count && device.All(held =>
            arrived.TryGetValue(held.Key, out var other) && new SyncJournalRecord(held.Value) is var record
            && record.SpaceId == other.Space && record.IsTombstone == other.IsTombstone
            && NativeSyncEvaluator.Equivalent(CloudForm(record), other.Body));
        int localSpaces = 0;
        foreach (var json in device.Values)
            if (new SyncJournalRecord(json) is var held && held.KindName == SyncRecordKind.Space.Name && held.Payload is not null)
                localSpaces++;
        int cloudSpaces = 0;
        foreach (var entry in arrived)
            if (entry.Key.StartsWith(SyncRecordKind.Space.RecordPrefix, StringComparison.Ordinal) && !entry.Value.IsTombstone)
                cloudSpaces++;
        return new(matches, device.Count, arrived.Count, localSpaces, cloudSpaces);
    }

    /// The body of `record`, which this journal holds, in the CloudKit form, or
    /// as the journal holds it when no client reads it.
    private static JsonNode? CloudForm(SyncJournalRecord record) {
        try {
            return SyncRecordBody.Read(record.Body, record.IsTombstone, SyncPayloadForm.Journal).Write(SyncPayloadForm.Cloud);
        } catch (UnreadableSyncPayloadException) {
            return record.Body;
        }
    }

    #endregion

    #region Actions - Encoding

    public byte[] Read() => encoded.Value;

    private byte[] Encode() {
        var value = metadata.DeepClone().AsObject();
        value[Key.Records] = new JsonArray(records.OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => p.Value.DeepClone()).ToArray());
        value[Key.PendingRecordIds] = new JsonArray(pending.Order(StringComparer.Ordinal)
            .Select(id => records[id][SyncJournalRecord.Key.Id]!.DeepClone()).ToArray());
        var result = Encoding.UTF8.GetBytes(value.ToJsonString());
        if (result.Length > MaximumBytes) throw new BrowserRuleException(BrowserRule.SyncSizeLimit);
        return result;
    }

    #endregion

    #region Mutators

    private static Dictionary<string, JsonObject> RecordMap(JsonArray values) {
        if (values.Count > MaximumRecords) throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
        var result = new Dictionary<string, JsonObject>(StringComparer.Ordinal);
        foreach (var value in values) {
            NativeSyncEvaluator.ValidateRecord(value!.AsObject());
            if (!result.TryAdd(new SyncJournalRecord(value.AsObject()).Name, value.AsObject()))
                throw new BrowserRuleException(BrowserRule.DuplicateSyncRecord);
        }
        return result;
    }

    #endregion

    #region Types

    /// One update of the journal under way: copies of its records, of what
    /// waits to upload and of its clock, which a new journal takes only once
    /// the update completes, so a failed update changes nothing.
    private sealed class Draft {
        #region Variables

        public Dictionary<string, JsonObject> Records;
        public readonly HashSet<string> Pending;
        private readonly Dictionary<string, JsonObject> before;
        private readonly JsonObject fields;
        private ulong clock;

        #endregion

        #region Constructors

        public Draft(NativeSyncJournal journal) {
            fields = journal.metadata.DeepClone().AsObject();
            before = journal.records;
            Records = new(before, StringComparer.Ordinal);
            Pending = new(journal.pending, StringComparer.Ordinal);
            clock = SyncJson.ULong(fields[SyncJournalRecord.Key.LogicalClock]!);
        }

        #endregion

        #region Actions - Records

        /// Copies of `incoming`, records in the journal's form, by name, with
        /// the clock past every version they carry. Throws when one holds the
        /// last clock, which would leave this journal no version to write a
        /// later edit at.
        public Dictionary<string, JsonObject> Arrive(JsonArray incoming) {
            var arrived = RecordMap(incoming.DeepClone().AsArray());
            foreach (var record in arrived.Values) clock = Math.Max(clock, new SyncJournalRecord(record).Clock);
            if (clock == ulong.MaxValue) throw new BrowserRuleException(BrowserRule.SyncClockExhausted);
            return arrived;
        }

        /// The payloads by record name that `payloads` stage, each keeping the
        /// additive fields the record it replaces carried, skipping those of a
        /// Space in `cleaning`.
        public Dictionary<string, JsonObject> Desired(JsonArray payloads, IReadOnlySet<Guid> cleaning) {
            var desired = new Dictionary<string, JsonObject>(StringComparer.Ordinal);
            foreach (var node in payloads) {
                var payload = node!.AsObject();
                if (cleaning.Contains(Id(PayloadSpace(payload)))) continue;
                var id = SyncJournalRecord.IdentityOf(payload);
                Records.TryGetValue(SyncJournalRecord.NameOf(id), out var previous);
                var previousPayload = previous is null ? null : new SyncJournalRecord(previous).Payload;
                // Closing and restoring a tab changes its record's kind, not the
                // tab: carry its additive fields across.
                var type = SyncPayloadType.Of(payload);
                if (previousPayload is null && type.Counterpart is { } counterpart
                    && Records.TryGetValue(counterpart.Kind.RecordName(Id(id[SyncJournalRecord.Key.Value])), out var other)
                    && new SyncJournalRecord(other).Payload is { } held)
                    previousPayload = SyncPayload.Envelope(type.Kind, type.Holding(counterpart.Subject(SyncPayload.ValueOf(held))));
                payload = NativeSyncCompatibility.Preserve(payload, previousPayload);
                if (!desired.TryAdd(SyncJournalRecord.NameOf(SyncJournalRecord.IdentityOf(payload)), payload))
                    throw new BrowserRuleException(BrowserRule.DuplicateSyncRecord);
            }
            if (desired.Count > MaximumRecords) throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
            return desired;
        }

        /// The record `payload` writes at the next version, keeping whatever
        /// else the record it replaces carried.
        public JsonObject Save(JsonObject payload) =>
            SyncJournalRecord.Saved(Records.GetValueOrDefault(SyncJournalRecord.NameOf(SyncJournalRecord.IdentityOf(payload))), payload,
                NextVersion());

        /// The tombstone of `previous` at the next version, deleted for
        /// `reason` at `now` in seconds since 2001.
        public JsonObject Delete(JsonObject previous, SyncDeletionReason reason, double now) {
            if (!double.IsFinite(now)) throw new BrowserRuleException(BrowserRule.InvalidSyncDate);
            return SyncJournalRecord.Deleted(previous, NextVersion(), reason, now);
        }

        /// Dates `record`, which this update made, at the next version.
        public void Restamp(JsonObject record) => record[SyncJournalRecord.Key.Version] = NextVersion();

        /// The journal the update made.
        public NativeSyncJournal Finish() {
            if (Records.Count > MaximumRecords) throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
            fields[SyncJournalRecord.Key.LogicalClock] = clock;
            var opened = Opened(fields);
            opened.UnionWith(SpaceRecords(before).Where(space => space.Payload is not null && OpensFreely(space)).Select(space => space.SpaceId));
            opened.IntersectWith(SpaceRecords(Records).Where(space => !OpensFreely(space)).Select(space => space.SpaceId));
            if (opened.Count == 0) fields.Remove(Key.OpenedSpaces);
            else fields[Key.OpenedSpaces] = new JsonArray([.. opened.Order().Select(id => (JsonNode)StoredSessionCodec.BareIdentity(id))]);
            return new(fields, Records, Pending);
        }

        private JsonObject NextVersion() {
            if (clock == ulong.MaxValue) throw new BrowserRuleException(BrowserRule.SyncClockExhausted);
            return SyncJournalRecord.VersionOf(++clock, fields[SyncJournalRecord.Key.DeviceId]!);
        }

        #endregion
    }

    #endregion
}
