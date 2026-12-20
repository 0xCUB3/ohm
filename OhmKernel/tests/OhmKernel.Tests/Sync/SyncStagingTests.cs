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
    public void ADisposableSeedSessionNeverStages() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!;
        Assert.NotNull(session["disposableSeedMarker"]);
        var (owner, sync) = Syncing(session);

        Rename(owner, session, fixture.Tab, "Seeded edit");
        sync.Flush();

        Assert.Empty(JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray());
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
