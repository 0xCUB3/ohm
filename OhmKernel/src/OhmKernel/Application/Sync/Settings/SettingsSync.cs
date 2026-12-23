using System.Collections.Immutable;
using System.Text;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

#region Types

/// Where another device's records came from: a linked device, iCloud's latest,
/// or everything iCloud holds.
internal enum SettingsSource { Peer, Cloud, WholeCloud }

#endregion

/// Keeps the settings the same on the person's devices, over whichever way
/// their Spaces sync. Each setting is an entry of its own in a ledger the
/// device store keeps: staged when the person changed it here, merged as
/// `SettingEntry` says when another device's arrives, and taken on in the
/// host's next turn, so the ledger always tells a change made here from one
/// that arrived. It takes its own lock before any other of the core's.
internal sealed class SettingsSync {
    #region Static Variables

    /// The clock of what was set before this device synced its settings, which
    /// nothing dates, so any change made since wins over it.
    private const ulong Undated = 1;

    /// How long changes gather before they are staged, so typing sends once.
    private static readonly TimeSpan Gathering = TimeSpan.FromMilliseconds(300);

    #endregion

    #region Variables

    private readonly Lock gate = new();
    private readonly OhmApp app;
    private readonly IClock clock;
    private readonly SettingTexts texts;
    private readonly AdBlockerSettings adBlocker;
    private readonly PlatformSettings platform = new();
    private readonly SettingsArea[] areas;
    /// Whether an entry waits for the host's turn to be taken on.
    private volatile bool waits;
    private int gathering;
    private object? followed;
    private bool stopped;

    private SettingsLedger Ledger => app.Device.SettingsLedger;

    #endregion

    #region Constructors

    public SettingsSync(OhmApp app, string? storageDirectory, IClock clock) {
        this.app = app;
        this.clock = clock;
        texts = new(storageDirectory is null ? null : Path.Combine(storageDirectory, "ContentFilter", "pieces"));
        adBlocker = new(app, texts);
        areas = [adBlocker, new BehaviorSettings(app), new SearchSettings(app), new LinkSettings(app), new ShortcutSettings(app), platform];
        waits = Waits(Ledger);
    }

    #endregion

    #region Actions - Staging

    /// Stages what the person changed since, and tells the transports when
    /// anything was. An area says all it has the first time, undated.
    public void Stage() {
        lock (gate) {
            if (stopped || app.SyncDeviceId is not { } device) return;
            var before = Ledger;
            var ledger = before;
            foreach (var area in areas.Where(area => area.IsReady)) {
                bool isFirst = !ledger.Begun.Contains(area.Name);
                ulong now = isFirst ? Undated : Next(ledger);
                foreach (var (name, value) in Shown(area, ledger)) {
                    var id = SettingEntry.IdOf(name);
                    var kept = ledger[id] ?? new(null, null, IsApplied: true, null, null);
                    if (!kept.IsApplied || JsonNode.DeepEquals(kept.Shown, value)) continue;
                    var entry = JsonNode.DeepEquals(kept.Entry?.Value, value) ? kept.Entry
                        : SettingEntry.Set(name, value, new(now, device), kept.Entry);
                    ledger = ledger.With(id, kept with { Entry = entry, Shown = value });
                }
                if (isFirst) ledger = ledger with { Begun = ledger.Begun.Add(area.Name) };
            }
            Keep(ledger, before);
        }
    }

    /// Each setting of `area` as this device has it, or null for one it has as
    /// it starts though the ledger knows it, without those that must not leave.
    private static Dictionary<string, JsonObject?> Shown(SettingsArea area, SettingsLedger ledger) {
        var values = new Dictionary<string, JsonObject>(StringComparer.Ordinal);
        var withheld = new HashSet<string>(StringComparer.Ordinal);
        area.Read(values, withheld, name => ledger[SettingEntry.IdOf(name)]?.Entry?.Value is not null);
        var known = ledger.Settings.Values.Select(kept => kept.Entry?.Name).OfType<string>().Where(area.Owns);
        return values.Keys.Union(known).Where(name => !withheld.Contains(name)).ToDictionary(name => name, name => values.GetValueOrDefault(name));
    }

    private ulong Next(SettingsLedger ledger) => Math.Max(ledger.Clock + 1, (ulong)Math.Max(0, clock.Now.ToUnixTimeMilliseconds()));

    /// The core finished a turn: stages soon when a setting may have changed.
    /// Called with the core's lock held.
    public void Follow() {
        var basis = app.Device.SettingsBasis;
        if (basis.Equals(followed)) return;
        followed = basis;
        StageSoon();
    }

    /// Stages what is left before the core closes, and nothing after.
    public void Stop() {
        lock (gate) {
            Stage();
            stopped = true;
        }
    }

    private void StageSoon() {
        if (Interlocked.Exchange(ref gathering, 1) == 1) return;
        _ = Task.Delay(Gathering).ContinueWith(_ => {
            Volatile.Write(ref gathering, 0);
            Stage();
        }, TaskScheduler.Default);
    }

    /// The platform said what it keeps itself.
    public void Keep(IReadOnlyList<PlatformSettingValue> values) {
        platform.Keep(values);
        StageSoon();
        if (waits) app.RequestTurn();
    }

    /// Keeps `ledger`, lets go of the pieces of text nothing names any more,
    /// and tells the transports. The caller holds the lock.
    private void Keep(SettingsLedger ledger, SettingsLedger before) {
        if (ReferenceEquals(ledger, before)) return;
        foreach (var gone in before.Pieces.Except(ledger.Pieces).Except(ledger.ArrivingPieces)) texts.Forget(gone);
        // An area that has nothing to say is only noted; the next save writes it.
        bool changed = !ReferenceEquals(ledger.Settings, before.Settings) || !ReferenceEquals(ledger.SentPieces, before.SentPieces);
        app.Device.KeepSettingsLedger(ledger, saves: changed);
        waits = Waits(ledger);
        if (changed) app.AnnounceSyncChanged();
    }

    /// Whether an entry this build reads waits; one from a newer build only passes through.
    private bool Waits(SettingsLedger ledger) =>
        ledger.Settings.Values.Any(kept => kept is { IsApplied: false, Entry: { } entry } && areas.Any(area => area.Owns(entry.Name)));

    #endregion

    #region Actions - Arriving

    /// Merges the settings among `records`, which came `from` there, and
    /// answers the others. What is of a part kept off this device is left out.
    public IReadOnlyList<SyncRecord> Take(IReadOnlyList<SyncRecord> records, SettingsSource from) {
        var off = app.Device.SyncPartsOff;
        var others = records.Where(record => !record.Kind.IsSetting && !off.Contains(SyncPart.Of(record.Kind))).ToList();
        if (app.SyncDeviceId is not { } device || (others.Count == records.Count && from != SettingsSource.WholeCloud)) return others;
        lock (gate) {
            Stage();
            var before = Ledger;
            var ledger = from == SettingsSource.WholeCloud ? before.Unsent() : before;
            foreach (var record in records.Where(record => record.Kind == SyncRecordKind.FilterText && !off.Contains(SyncPart.AdBlocker))) {
                if (SettingTexts.NameOf(record.Body) != record.Id) continue;
                texts.Keep(record.Body);
                if (from != SettingsSource.Peer) ledger = ledger with { SentPieces = ledger.SentPieces.Add(record.Id) };
            }
            foreach (var record in records.Where(record => record.Kind.IsSetting && record.Kind != SyncRecordKind.FilterText)) {
                if (Entry(record) is not { } entry || off.Contains(SyncPart.Of(entry.Kind))) continue;
                var kept = ledger[entry.Id] ?? new(null, null, IsApplied: true, null, null);
                if (from != SettingsSource.Peer) kept = kept with { Sent = entry.Version };
                if (kept.Arriving is null || kept.Arriving.Version.CompareTo(entry.Version) < 0) kept = kept with { Arriving = entry };
                ledger = ledger.With(entry.Id, kept);
            }
            // One whose text has a piece still to come waits for it.
            foreach (var (id, kept) in ledger.Settings)
                if (kept.Arriving is { } entry && entry.Pieces.All(texts.Holds)) {
                    var merged = kept.Entry?.Merging(entry, () => new(Next(ledger), device),
                        (first, second) => texts.Unite(first, second, adBlocker.MaximumBytes(entry.Name))) ?? entry;
                    ledger = ledger.With(id, kept with {
                        Entry = merged,
                        Arriving = null,
                        IsApplied = kept.IsApplied && JsonNode.DeepEquals(merged.Value, kept.Shown)
                    });
                }
            Keep(ledger, before);
            if (waits) app.RequestTurn();
        }
        return others;
    }

    private static SettingEntry? Entry(SyncRecord record) {
        try {
            return SettingEntry.Decoded(JsonNode.Parse(record.Body), record.Version) is { } entry && entry.Id == record.Id && entry.Kind == record.Kind ? entry : null;
        } catch (System.Text.Json.JsonException) {
            return null;
        }
    }

    /// Takes on what arrived, in the host's turn, and answers what changed. An
    /// area that is not open yet takes its own on once it is.
    public IReadOnlyList<Change> Apply() {
        if (!waits) return [];
        lock (gate) {
            var before = Ledger;
            var ledger = before;
            var changes = new List<Change>();
            foreach (var area in areas.Where(area => area.IsReady)) {
                var arrived = ledger.Settings.Where(entry => entry.Value is { IsApplied: false, Entry: { } waiting } && area.Owns(waiting.Name)
                    && !app.Device.SyncPartsOff.Contains(SyncPart.Of(waiting.Kind))).ToList();
                if (arrived.Count == 0) continue;
                changes.AddRange(Take(area, arrived.ToDictionary(entry => entry.Value.Entry!.Name, entry => entry.Value.Entry!.Value)));
                var shown = Shown(area, ledger);
                foreach (var (id, kept) in arrived)
                    ledger = ledger.With(id, kept with { IsApplied = true, Shown = shown.GetValueOrDefault(kept.Entry!.Name) });
                if (area == adBlocker) changes.AddRange(adBlocker.RemoveDoubles());
            }
            Keep(ledger, before);
            return changes;
        }
    }

    /// Has `area` take on all of `changed`, or each alone when one of them, as
    /// a newer build may write, is not what it reads.
    private static IEnumerable<Change> Take(SettingsArea area, Dictionary<string, JsonObject?> changed) {
        try {
            return area.Take(changed);
        } catch (Exception error) when (changed.Count > 1 && IsUnreadable(error)) {
            return [.. changed.SelectMany(entry => Take(area, new() { [entry.Key] = entry.Value }))];
        } catch (Exception error) when (IsUnreadable(error)) {
            return [];
        }
    }

    private static bool IsUnreadable(Exception error) => error is InvalidOperationException or FormatException or Rejected or ArgumentException;

    #endregion

    #region Actions - Leaving

    /// Every setting a linked device may take.
    public IEnumerable<SyncManifestEntry> Manifest() {
        Stage();
        var ledger = Ledger;
        return [.. Leaving(ledger).Select(entry => new SyncManifestEntry(new(entry.Kind, entry.Id), entry.Id, entry.Version, IsTombstone: false)),
            .. LeavingPieces(ledger).Select(piece => new SyncManifestEntry(new(SyncRecordKind.FilterText, piece), piece, PieceVersion(piece), IsTombstone: false))];
    }

    /// What waits to upload, and what iCloud holds that nothing names any more
    /// once nothing waits.
    public (IReadOnlyList<SyncRecordReference> Uploads, IReadOnlyList<SyncRecordReference> Removals) Pending() {
        Stage();
        var ledger = Ledger;
        List<SyncRecordReference> uploads = [
            .. LeavingPieces(ledger).Where(piece => !ledger.SentPieces.Contains(piece)).Select(piece => new SyncRecordReference(SyncRecordKind.FilterText, piece)),
            .. Leaving(ledger).Where(entry => ledger[entry.Id]!.Sent != entry.Version).Select(entry => new SyncRecordReference(entry.Kind, entry.Id))
        ];
        return (uploads, uploads.Count > 0 || app.Device.SyncPartsOff.Contains(SyncPart.AdBlocker) ? []
            : [.. ledger.SentPieces.Except(ledger.Pieces).Except(ledger.ArrivingPieces).Select(piece => new SyncRecordReference(SyncRecordKind.FilterText, piece))]);
    }

    /// The record `reference` names, or null when it does not leave this device.
    public SyncRecord? Record(SyncRecordReference reference) {
        var ledger = Ledger;
        if (reference.Kind == SyncRecordKind.FilterText)
            return LeavingPieces(ledger).Contains(reference.Id) && texts.Read(reference.Id) is { } bytes
                ? new(reference.Kind, reference.Id, reference.Id, PieceVersion(reference.Id), Schema: 1, bytes, IsTombstone: false) : null;
        return Leaving(ledger).FirstOrDefault(entry => entry.Id == reference.Id) is { } entry
            ? new(reference.Kind, entry.Id, entry.Id, entry.Version, Schema: 1, Encoding.UTF8.GetBytes(entry.Encoded().ToJsonString()), IsTombstone: false) : null;
    }

    /// iCloud saved `uploaded` and let go of `removed`.
    public void Acknowledge(IEnumerable<UploadedRecord> uploaded, IEnumerable<SyncRecordReference> removed) {
        lock (gate) {
            var before = Ledger;
            var ledger = before;
            foreach (var record in uploaded.Where(record => record.Record.Kind.IsSetting))
                if (record.Record.Kind == SyncRecordKind.FilterText) ledger = ledger with { SentPieces = ledger.SentPieces.Add(record.Record.Id) };
                else if (ledger[record.Record.Id] is { } kept) ledger = ledger.With(record.Record.Id, kept with { Sent = record.Version });
            foreach (var piece in removed.Where(piece => piece.Kind == SyncRecordKind.FilterText))
                ledger = ledger with { SentPieces = ledger.SentPieces.Remove(piece.Id) };
            if (!ReferenceEquals(ledger, before)) app.Device.KeepSettingsLedger(ledger, saves: true);
        }
    }

    private IEnumerable<SettingEntry> Leaving(SettingsLedger ledger) {
        var off = app.Device.SyncPartsOff;
        return ledger.Settings.Values.Select(kept => kept.Entry).OfType<SettingEntry>().Where(entry => !off.Contains(SyncPart.Of(entry.Kind)));
    }

    private IEnumerable<Guid> LeavingPieces(SettingsLedger ledger) =>
        app.Device.SyncPartsOff.Contains(SyncPart.AdBlocker) ? [] : ledger.Pieces.Where(texts.Holds);

    /// A piece never changes, so every device has it at one version.
    private static SyncVersion PieceVersion(Guid piece) => new(Undated, piece);

    #endregion
}
