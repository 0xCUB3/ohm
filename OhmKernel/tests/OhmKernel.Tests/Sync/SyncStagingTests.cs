using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    /// A persistent session that syncs, after its launch stage.
    private static (NativeSessionAuthority Session, NativeSyncAuthority Sync) Syncing(JsonNode session) {
        var owner = TestWorkspaces.Session(session);
        return (owner, Syncing(owner));
    }

    /// A sync component `owner` stages into, with the launch stage run.
    private static NativeSyncAuthority Syncing(NativeSessionAuthority owner) {
        var sync = new NativeSyncAuthority(NativeSyncJournal.Fresh(Guid.NewGuid()));
        owner.AttachSync(sync);
        sync.Flush();
        return sync;
    }

    /// Renames `tab` in the session's first Space through the session's own
    /// handler, where a device routes the intent.
    private static void Rename(NativeSessionAuthority owner, JsonNode session, Guid tab, string title) =>
        owner.Handle(new RenameTab(Guid.Empty, SpaceId(session["spaces"]![0]!), tab, title), DateTimeOffset.UtcNow, new TestIds());

    [Fact]
    public void RepeatedEditsKeepTheirOrderAcrossFailedSupersessionAndCommit() {
        var fixture = SavedSession();
        var (owner, sync) = Syncing(fixture.Document["session"]!);
        var original = owner.Current;
        var renamed = WithTabTitle(original, fixture.Tab, "Renamed");
        var folder = Guid.NewGuid();
        var edit = SyncStaging.Edit.Emptying([folder]);
        sync.Queue(original, renamed, edit);
        var first = Assert.IsType<SyncStager.Request>(sync.Supersede());
        sync.Queue(renamed, original, SyncStaging.Expiry);
        sync.Queue(original, renamed, edit);
        sync.Requeue(first);
        var retry = Assert.IsType<SyncStager.Request>(sync.Supersede());

        Assert.Single(first.Removals.Edits);
        Assert.Equal([renamed, original, renamed], retry.Removals.Edits.Select(change => change.Next));
        Assert.Contains(SyncRecordKind.Folder.RecordName(folder), retry.Removals.Emptied);
        sync.Requeue(retry);
        sync.Flush();

        sync.Queue(renamed, original, SyncStaging.Edit);
        var last = Assert.IsType<SyncStager.Request>(sync.Supersede());
        Assert.Same(original, Assert.Single(last.Removals.Edits).Next);
        Assert.Empty(last.Removals.Emptied);
        sync.Requeue(last);
        sync.Flush();
    }

    [Fact]
    public void ARecordAnEarlierEditOfABurstRemovedIsDeletedForThatEditsReason() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var device = new TestDevice(session);
        var (owner, sync) = (device.Authority, Syncing(device.Authority));
        var folder = Guid.NewGuid();
        device.Send(new CreateFolder(device.Workspace, fixture.Space, folder, TabPlacement.Saved, null, "Doomed",
            FolderState.DefaultColor, "folder", [], LeavesSplits: false));
        sync.Flush();
        JsonNode FolderRecord() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray().Single(record =>
            record!["id"]!["kind"]!.GetValue<string>() == "folder" && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == folder)!;
        Assert.NotNull(FolderRecord()["payload"]);

        // The rename is the newest edit, but it did not remove the folder.
        device.Send(new DeleteFolder(device.Workspace, fixture.Space, folder));
        Rename(owner, session, fixture.Tab, "Renamed after the deletion");
        sync.Flush();

        Assert.Equal("explicitDelete", FolderRecord()["tombstone"]!["reason"]!.GetValue<string>());
    }

    [Fact]
    public void ADisposableSeedStagesNothingUntilItIsUsedAndThenAllOfIt() {
        var fixture = UntouchedSession(); var session = fixture.Document["session"]!;
        using var device = new TestDevice(session);
        var (owner, sync) = (device.Authority, Syncing(device.Authority));
        JsonArray Records() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray();

        device.Send(new SetSpaceIdentity(device.Workspace, fixture.Space, "Seeded edit", "book", SpaceAccent.Teal));
        sync.Flush();
        Assert.NotNull(owner.Current.DisposableSeedMarker);
        Assert.Empty(Records());

        device.Send(new OpenTab(device.Workspace, device.Showing(session), fixture.Space, Guid.NewGuid(), new TabContent("https://used.example/", null, "Used"),
            TabPlacement.Current, AfterTabId: null, Shows: false));
        sync.Flush();
        Assert.Null(owner.Current.DisposableSeedMarker);
        Assert.Contains(Records(), record => record!["id"]!["kind"]!.GetValue<string>() == "space");
        Assert.Contains(Records(), record => record!["id"]!["kind"]!.GetValue<string>() == "tab");
    }

    [Fact]
    public void ARequeuedObsoleteStageNeverOverwritesANewerCommittedEditOrSave() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var device = new TestDevice(session);
        var (owner, sync) = (device.Authority, Syncing(device.Authority));
        string TabTitle() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray()
            .Single(record => record!["id"]!["kind"]!.GetValue<string>() == "tab"
                && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == fixture.Tab)!["payload"]!["value"]!["title"]!.GetValue<string>();

        // Case 1: newer edit queued and committed through the worker.
        var initial = owner.Current;
        var first = WithTabTitle(initial, fixture.Tab, "First");
        var second = WithTabTitle(initial, fixture.Tab, "Second");
        sync.Queue(initial, first, SyncStaging.Edit);
        var replaced = sync.Supersede();
        Assert.NotNull(replaced);

        sync.Queue(first, second, SyncStaging.Edit);
        sync.Flush();
        Assert.Equal("Second", TabTitle());

        sync.Requeue(replaced);
        sync.Flush();
        Assert.Equal("Second", TabTitle());

        // Case 2: newer edit committed outside the worker through StageWithSave.
        var third = WithTabTitle(second, fixture.Tab, "Third");
        var fourth = WithTabTitle(second, fixture.Tab, "Fourth");
        sync.Queue(second, third, SyncStaging.Edit);
        var replacedBeforeSave = sync.Supersede();
        Assert.NotNull(replacedBeforeSave);

        using (var saved = sync.StageWithSave(second, fourth, SyncStaging.Batch)) {
            saved.CommitDurably();
        }
        Assert.Equal("Fourth", TabTitle());

        sync.Requeue(replacedBeforeSave);
        sync.Flush();
        Assert.Equal("Fourth", TabTitle());
    }

    [Fact]
    public void ARequeuedStageStillCommitsWhenOnlyAnAcknowledgementCommittedMeanwhile() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var device = new TestDevice(session);
        var (owner, sync) = (device.Authority, Syncing(device.Authority));
        string TabTitle() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray()
            .Single(record => record!["id"]!["kind"]!.GetValue<string>() == "tab"
                && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == fixture.Tab)!["payload"]!["value"]!["title"]!.GetValue<string>();

        var initial = owner.Current;
        var edited = WithTabTitle(initial, fixture.Tab, "Requeued edit");
        sync.Queue(initial, edited, SyncStaging.Edit);
        var replaced = sync.Supersede();
        Assert.NotNull(replaced);

        NativeSessionAuthority.Acknowledging(sync, []);
        sync.Requeue(replaced);
        sync.Flush();

        Assert.Equal("Requeued edit", TabTitle());
    }

    [Fact]
    public void SupersedingTwiceWhileStagingIsInFlightDoesNotReturnTheStaleStage() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        var owner = TestWorkspaces.Session(session);
        var clock = new SignalingClock(DateTimeOffset.UtcNow);
        var sync = new NativeSyncAuthority(NativeSyncJournal.Fresh(Guid.NewGuid()), clock);
        owner.AttachSync(sync);
        sync.Flush();
        clock.Arm(afterReads: 1);

        var initial = owner.Current;
        var older = WithTabTitle(initial, fixture.Tab, "Older");
        var newer = WithTabTitle(initial, fixture.Tab, "Newer");

        // Hold a transaction so the worker blocks inside Begin() while staging holds `older`.
        using var blocker = sync.BeginTransaction();
        sync.Queue(initial, older, SyncStaging.Creation);
        sync.TurnEnded();
        Assert.True(clock.Reached.Wait(TimeSpan.FromSeconds(10)));
        lock (NativeSessionAuthority.Gate) { }

        var first = sync.Supersede();
        var second = sync.Supersede();
        Assert.NotNull(first);
        Assert.Same(older, first.Session);
        Assert.Null(second);

        sync.Queue(older, newer, SyncStaging.Edit);
        var third = sync.Supersede();
        var fourth = sync.Supersede();
        Assert.NotNull(third);
        Assert.Same(newer, third.Session);
        Assert.Null(fourth);
        Assert.Same(newer, SyncStager.Request.Covering(third, fourth)!.Session);
        Assert.Same(newer, SyncStager.Request.Covering(third, first)!.Session);

        blocker.Dispose();
        sync.Flush();
    }

    [Fact]
    public void AnOlderSealedCommitNeverDropsANewerRequeuedEdit() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var device = new TestDevice(session);
        var (owner, sync) = (device.Authority, Syncing(device.Authority));
        var folder = Guid.NewGuid();
        device.Send(new CreateFolder(device.Workspace, fixture.Space, folder, TabPlacement.Saved, null, "Doomed",
            FolderState.DefaultColor, "folder", [], LeavesSplits: false));
        sync.Flush();
        JsonNode FolderRecord() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray().Single(record =>
            record!["id"]!["kind"]!.GetValue<string>() == "folder" && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == folder)!;
        string TabTitle() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray()
            .Single(record => record!["id"]!["kind"]!.GetValue<string>() == "tab"
                && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == fixture.Tab)!["payload"]!["value"]!["title"]!.GetValue<string>();

        // Older edit S is sealed and waiting to commit outside the gate.
        var initial = owner.Current;
        var older = WithTabTitle(initial, fixture.Tab, "Older");
        sync.Queue(initial, older, SyncStaging.Edit);
        var olderRequest = sync.Supersede();
        Assert.NotNull(olderRequest);
        var sealedOlder = sync.BeginTransaction();
        try {
            sealedOlder.CoversVersion = olderRequest.QueueVersion;
            sealedOlder.Stage(older, SyncDeletionReason.Superseded, new Dictionary<string, SyncDeletionReason>(),
                StoredSessionCodec.Seconds(DateTimeOffset.UtcNow));
            Assert.True(sealedOlder.Seal());

            // Newer edit R explicitly deletes the folder, then is superseded.
            device.Send(new DeleteFolder(device.Workspace, fixture.Space, folder));
            var replacedNewer = sync.Supersede();
            Assert.NotNull(replacedNewer);
            Assert.True(replacedNewer.QueueVersion > olderRequest.QueueVersion);

            // Older sealed stage S commits (watermark advances only to S, not R).
            sealedOlder.Commit();
            Assert.Equal("Older", TabTitle());
            Assert.NotNull(FolderRecord()["payload"]);

            // The superseding operation fails and requeues R; R must still commit.
            sync.Requeue(replacedNewer);
        } catch {
            sealedOlder.Dispose();
            throw;
        }
        sync.Flush();

        Assert.Equal("explicitDelete", FolderRecord()["tombstone"]!["reason"]!.GetValue<string>());
    }

    [Fact]
    public void ExplicitRemovalsSurviveSupersessionWhenAConcurrentEditCommits() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var device = new TestDevice(session);
        var (owner, sync) = (device.Authority, Syncing(device.Authority));
        var folder = Guid.NewGuid();
        device.Send(new CreateFolder(device.Workspace, fixture.Space, folder, TabPlacement.Saved, null, "Doomed",
            FolderState.DefaultColor, "folder", [], LeavesSplits: false));
        sync.Flush();
        JsonNode FolderRecord() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray().Single(record =>
            record!["id"]!["kind"]!.GetValue<string>() == "folder" && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == folder)!;
        string TabCustomTitle() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray()
            .Single(record => record!["id"]!["kind"]!.GetValue<string>() == "tab"
                && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == fixture.Tab)!["payload"]!["value"]!["customTitle"]!.GetValue<string>();

        // Explicit deletion A is superseded before it stages.
        device.Send(new DeleteFolder(device.Workspace, fixture.Space, folder));
        var supersededDelete = sync.Supersede();
        Assert.NotNull(supersededDelete);

        // Concurrent rename B queues and commits while the superseding operation runs.
        Rename(owner, session, fixture.Tab, "Renamed after delete");
        sync.Flush();

        // The superseding operation fails and tries to requeue A.
        sync.Requeue(supersededDelete);
        sync.Flush();

        Assert.Equal("Renamed after delete", TabCustomTitle());
        Assert.Equal("explicitDelete", FolderRecord()["tombstone"]!["reason"]!.GetValue<string>());
    }

    [Fact]
    public async Task StageWithSaveRacingWithRequeueNeverLetsAnOlderStageOverwriteIt() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        var owner = TestWorkspaces.Session(session);
        var clock = new SignalingClock(DateTimeOffset.UtcNow);
        var sync = new NativeSyncAuthority(NativeSyncJournal.Fresh(Guid.NewGuid()), clock);
        owner.AttachSync(sync);
        sync.Flush();
        string TabTitle() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray()
            .Single(record => record!["id"]!["kind"]!.GetValue<string>() == "tab"
                && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == fixture.Tab)!["payload"]!["value"]!["title"]!.GetValue<string>();

        var initial = owner.Current;
        var older = WithTabTitle(initial, fixture.Tab, "Older");
        var saved = WithTabTitle(initial, fixture.Tab, "Saved");

        // Queue older edit S and supersede it.
        sync.Queue(initial, older, SyncStaging.Creation);
        var replaced = sync.Supersede();
        Assert.NotNull(replaced);

        // Block transactions so the requeued worker holds S while entering Begin().
        clock.Arm(afterReads: 0);
        using (var blocker = sync.BeginTransaction()) {
            sync.Requeue(replaced);
            sync.TurnEnded();
            Assert.True(clock.Reached.Wait(TimeSpan.FromSeconds(10)));

            // Run StageWithSave concurrently so it waits on the same Begin(),
            // then release blocker and commit the save.
            var saveTask = Task.Run(() => {
                using var transaction = sync.StageWithSave(initial, saved, SyncStaging.Batch);
                transaction.CommitDurably();
            });
            blocker.Dispose();
            await saveTask.WaitAsync(TimeSpan.FromSeconds(10));
        }

        // Wait for the worker to finish, then confirm a stale Requeue is ignored.
        sync.Flush();
        Assert.Equal("Saved", TabTitle());
        sync.Requeue(replaced);
        sync.Flush();
        Assert.Equal("Saved", TabTitle());
    }

    private static SessionState WithTabTitle(SessionState session, Guid tabId, string title) => session with {
        Spaces = [.. session.Spaces.Select(space => space with {
            Tabs = [.. space.Tabs.Select(tab => tab.Id == tabId ? tab with { Title = title } : tab)]
        })]
    };

    private sealed class SignalingClock : IClock {
        private readonly DateTimeOffset now;
        private int remaining = int.MaxValue;
        public ManualResetEventSlim Reached { get; } = new(false);

        public SignalingClock(DateTimeOffset now) => this.now = now;

        public void Arm(int afterReads) {
            Reached.Reset();
            Volatile.Write(ref remaining, afterReads);
        }

        public DateTimeOffset Now {
            get {
                if (Interlocked.Decrement(ref remaining) < 0) {
                    Reached.Set();
                    return now + TimeSpan.FromHours(1);
                }
                return now;
            }
        }
    }
}
