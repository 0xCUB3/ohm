using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Static Variables

    /// When the devices of these tests start browsing.
    private static readonly DateTimeOffset Start = new(2030, 1, 1, 0, 0, 0, TimeSpan.Zero);

    #endregion

    #region Types

    /// One device a person browses on, with everything it syncs over: the
    /// direct link to another device, and the cloud both sign in to.
    private sealed class SyncedDevice : IDisposable {
        #region Variables

        private readonly StorageDirectory directory = new();
        private StoredSync stored;
        private readonly TestClock clock;
        /// How much of the cloud's log this device fetched.
        private int fetched;

        public Guid Window { get; } = Guid.NewGuid();
        public Guid Workspace => stored.Workspace;
        public OhmApp App => stored.App;
        public SessionState Session => stored.Session.Current;
        public IReadOnlyList<SyncRecord> Records => stored.App.Query(new RecordsToUpload([.. stored.App.Query(new SyncJournalManifest()).Entries
            .Select(entry => entry.Record)])).Records;

        private IReadOnlyList<SyncRecordKind> Takes => stored.App.Query(new SyncJournalManifest()).Takes;

        #endregion

        #region Constructors

        public SyncedDevice(JsonObject document, TestClock clock, bool isUnused = false, JsonObject? journal = null, DevicePlatform? platform = null) {
            this.clock = clock;
            stored = StoredSyncing(directory, document, keepsSeed: isUnused, journal: journal, clock: clock, platform: platform);
            Send(new OpenWindow(Window, Workspace, Saved: false, null, null, [], RestoresTabs: true));
        }

        #endregion

        #region Actions - Browsing

        public void Send(Intent intent) {
            clock.Now += TimeSpan.FromSeconds(1);
            stored.App.Send(intent);
            stored.App.Drain();
            stored.Sync.Flush();
        }

        public Guid Open(Guid space, string address, bool shows = false) {
            var tab = Guid.NewGuid();
            Send(new OpenTab(Workspace, Window, space, tab, new TabContent(address, null, address), TabPlacement.Current, null, shows));
            return tab;
        }

        /// Deletes `space` and the data its profile kept.
        public void DeleteSpace(Guid space) {
            var operation = Guid.NewGuid();
            Send(new BeginDeletingSpace(Workspace, Window, space, operation));
            Send(new DeleteProfileData(Guid.NewGuid(), Session.KnownSpace(space).OwnProfileId, Ephemeral: false));
            Send(new FinishDeletingSpace(Workspace, Window, space, operation));
        }

        public void Unlock(Guid space) => TestGrants.Unlock(stored.App.Send, Workspace, space);

        /// The tab this device's window shows in `space`.
        public Guid? Shown(Guid space) => stored.App.Device.PublishedWindows[Window].ShownTabs
            .SingleOrDefault(shown => shown.SpaceId == space)?.TabId;

        #endregion

        #region Actions - Syncing

        /// Exchanges with `other` over the direct link, as `PeerSyncEngine`
        /// does, and answers how many records either took.
        public int Link(SyncedDevice other) {
            var (mine, theirs) = (Records, other.Records);
            return Take(Newer(theirs, mine, Takes)) + other.Take(Newer(mine, theirs, other.Takes));
        }

        /// Fetches what `cloud` took since this device last did, then uploads
        /// what waits, and answers how many records moved.
        public int Cloud(List<SyncRecord> cloud) {
            var news = cloud.Skip(fetched).GroupBy(record => (record.Kind, record.Id)).Select(versions => versions.Last()).ToArray();
            if (news.Length > 0) stored.App.Send(new MergeSyncRecords(news));
            stored.App.Drain();
            stored.Sync.Flush();
            var pending = stored.App.Query(new PendingUploads());
            var uploads = stored.App.Query(new RecordsToUpload(pending.Records)).Records;
            cloud.AddRange(uploads);
            fetched = cloud.Count;
            if (uploads.Count + pending.Removals.Count > 0)
                stored.App.Send(new AcknowledgeUploads([.. uploads.Select(record => new UploadedRecord(new(record.Kind, record.Id), record.Version))],
                    pending.Removals));
            return news.Length + uploads.Count;
        }

        private int Take(SyncRecord[] records) {
            if (records.Length > 0) stored.App.Send(new MergePeerSyncRecords(records));
            stored.App.Drain();
            stored.Sync.Flush();
            return records.Length;
        }

        private static SyncRecord[] Newer(IReadOnlyList<SyncRecord> theirs, IReadOnlyList<SyncRecord> mine, IReadOnlyList<SyncRecordKind> takes) {
            var held = mine.ToDictionary(record => (record.Kind, record.Id), record => record.Version);
            return [.. theirs.Where(record => takes.Contains(record.Kind) && (!held.TryGetValue((record.Kind, record.Id), out var version) || record.Version.CompareTo(version) > 0))];
        }

        #endregion

        #region Actions - Comparing

        /// The tabs open on this device that others can list.
        public HashSet<Guid> OpenTabs => [.. Session.StayingSpaces.SelectMany(space => space.Tabs
            .Where(tab => !tab.IsStartPage && !tab.Placement.IsDurable && !space.ClosedElsewhere.Contains(tab.Id))).Select(tab => tab.Id)];

        /// The tabs this device lists as open on others.
        public HashSet<Guid> TabsElsewhere => [.. stored.App.Query(new TabsOnOtherDevices()).Devices.SelectMany(device => device.Tabs)
            .Select(tab => tab.Id)];

        /// What the device a tab is open on is called here.
        public (string Name, string Symbol) Named(Guid tab) => stored.App.Query(new TabsOnOtherDevices()).Devices
            .Single(device => device.Tabs.Any(open => open.Id == tab)).Device is { } device ? (device.Name, device.Symbol) : default;

        /// What every device shares, as text two of them compare: the Spaces,
        /// what they keep, and what was closed and visited there.
        public string Shared() => string.Join('\n', Session.StayingSpaces.Select(space => string.Join("\n  ", [
            $"{space.Id} {space.Settings.Name} {space.Settings.Symbol} {space.Settings.Accent.Name} {space.Instructions?.Text}",
            .. space.Folders.Where(folder => folder.Location.IsDurable).Select(folder => $"folder {folder.Id} {folder.Title} {folder.ParentId}"),
            .. space.Tabs.Where(tab => tab.Placement.IsDurable && !space.ClosedElsewhere.Contains(tab.Id)).Select(tab => $"{tab.Placement.Name} {tab.Id} {tab.Url} {tab.FolderId}"),
            .. space.ArchivedTabs.Select(archived => $"archived {archived.Tab.Id}").Order(StringComparer.Ordinal),
            .. space.History.Select(entry => $"visit {entry.Id}").Order(StringComparer.Ordinal)])));

        /// Quits and opens again on what the device kept, once `meanwhile` had
        /// the folder of its filter lists.
        public void Relaunch(Action<string>? meanwhile = null) {
            stored.Dispose();
            meanwhile?.Invoke(Path.Combine(directory.Path, "ContentFilter", "lists"));
            var app = new OhmApp(new AppConfiguration(directory.Path, stored.App.Device.Platform), clock, new TestIds());
            var (workspace, _) = TestWorkspaces.OpenStored(app);
            stored = new(app, workspace, app.Workspace(workspace), app.StoredSync!);
            Send(new OpenWindow(Window, Workspace, Saved: false, null, null, [], RestoresTabs: true));
        }

        public void Dispose() {
            stored.Dispose();
            directory.Dispose();
        }

        #endregion
    }

    #endregion

    #region Actions - Tests

    /// Whatever two devices do, in whatever order they sync and over whichever
    /// paths, they come to share the same Spaces and what those keep, each lists
    /// the other's open tabs and has none of them as its own, they stop sending
    /// once they do, and every page a person opened and did not delete is kept.
    [Theory]
    [InlineData(true, false)]
    [InlineData(false, true)]
    [InlineData(true, true)]
    public void TwoDevicesConvergeWhateverTheOrderAndLoseNothing(bool links, bool clouds) {
        for (int seed = 0; seed < 12; seed++) {
            var random = new Random(seed);
            var clock = new TestClock(Start);
            using var first = new SyncedDevice(SavedSession().Document, clock);
            using var second = new SyncedDevice(seed % 2 == 0 ? SavedSession().Document : UntouchedSession().Document, clock, isUnused: seed % 2 == 1);
            List<SyncRecord> cloud = [];
            Dictionary<Guid, Guid> opened = [];
            HashSet<Guid> deletedSpaces = [];
            SyncedDevice[] devices = [first, second];

            void Sync() {
                if (links && (!clouds || random.Next(2) == 0)) _ = devices[random.Next(2)] == first ? first.Link(second) : second.Link(first);
                else _ = devices[random.Next(2)].Cloud(cloud);
            }
            for (int step = 0; step < 30; step++) {
                // A device goes unsynced for a while whenever nothing here syncs.
                if (random.Next(4) == 0) Sync();
                Edit(devices[random.Next(2)], random, opened, deletedSpaces);
            }
            int moved = 1;
            for (int round = 0; round < 12 && moved > 0; round++) {
                moved = 0;
                if (links) moved += first.Link(second);
                if (clouds) moved += first.Cloud(cloud) + second.Cloud(cloud);
            }

            Assert.True(moved == 0, $"seed {seed}: the devices never stop sending");
            Assert.True(first.Shared() == second.Shared(), $"seed {seed}:\n{first.Shared()}\n\n{second.Shared()}");
            Assert.True(first.OpenTabs.SetEquals(second.TabsElsewhere) && second.OpenTabs.SetEquals(first.TabsElsewhere),
                $"seed {seed}: a device lists other tabs than the other has open");
            var held = devices.SelectMany(device => device.Session.Spaces).SelectMany(space => space.Tabs.Concat(space.ArchivedTabs.Select(archived => archived.Tab)))
                .Select(tab => tab.Id).ToHashSet();
            Assert.True(opened.All(page => held.Contains(page.Key) || deletedSpaces.Contains(page.Value)), $"seed {seed}: a page was lost");
            Assert.DoesNotContain(first.Session.StayingSpaces, space => deletedSpaces.Contains(space.Id));
        }
    }

    /// A device a person never used takes what a used one holds and wipes
    /// nothing, whichever side starts and over either path.
    [Theory]
    [InlineData(true, true)]
    [InlineData(true, false)]
    [InlineData(false, true)]
    public void AnUnusedDeviceJoinsAUsedOneAndWipesNothing(bool links, bool unusedFirst) {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var used = new SyncedDevice(saved.Document, clock);
        using var unused = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        var before = used.Shared();
        List<SyncRecord> cloud = [];

        for (int round = 0; round < 3; round++) {
            if (links) _ = unusedFirst ? unused.Link(used) : used.Link(unused);
            else foreach (var device in unusedFirst ? [unused, used] : new[] { used, unused }) device.Cloud(cloud);
        }

        Assert.Equal(before, used.Shared());
        Assert.Equal(before, unused.Shared());
        // It opens on the Space's Start Page, not on a tab nobody chose there.
        var arrived = unused.Session.KnownSpace(saved.Space);
        Assert.True(arrived.Tabs.Single(tab => tab.Id == unused.Shown(saved.Space)).IsStartPage);
    }

    /// A tab, a folder and a Space deleted on one device stay deleted on both,
    /// though the other device, offline meanwhile, renamed, moved and used
    /// them later.
    [Fact]
    public void ALaterEditMadeOfflineNeverRevivesWhatAnotherDeviceDeleted() {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var first = new SyncedDevice(saved.Document, clock);
        using var second = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        var space = Guid.NewGuid();
        first.Send(new CreateSpace(first.Workspace, first.Window, space));
        var folder = first.Session.KnownSpace(saved.Space).Folders[0].Id;
        first.Link(second);

        first.Send(new DeleteTab(first.Workspace, first.Window, saved.Space, saved.Tab));
        first.Send(new DeleteFolder(first.Workspace, saved.Space, folder));
        first.DeleteSpace(space);
        second.Send(new RenameTab(second.Workspace, saved.Space, saved.Tab, "Renamed later"));
        second.Send(new RenameFolder(second.Workspace, saved.Space, folder, "Renamed later"));
        second.Send(new SetSpaceIdentity(second.Workspace, space, "Renamed later", "star", SpaceAccent.Rose));
        for (int round = 0; round < 3; round++) first.Link(second);

        foreach (var device in new[] { first, second }) {
            Assert.DoesNotContain(device.Session.StayingSpaces, kept => kept.Id == space);
            Assert.DoesNotContain(device.Session.KnownSpace(saved.Space).Tabs, tab => tab.Id == saved.Tab);
            Assert.Empty(device.Session.KnownSpace(saved.Space).Folders);
        }
        Assert.Equal(first.Shared(), second.Shared());
    }

    /// What a locked Space holds never leaves the device, over either path. A
    /// Space other devices hold locks there too; one that was never open here
    /// is not even named. Once it opens freely again, it syncs whole.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void ALockedSpaceStaysPutUntilItOpensFreely(bool links) {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var first = new SyncedDevice(saved.Document, clock);
        using var second = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        List<SyncRecord> cloud = [];
        void Sync() {
            for (int round = 0; round < 3; round++) {
                if (links) first.Link(second);
                else { first.Cloud(cloud); second.Cloud(cloud); }
            }
        }
        Sync();

        first.Send(new SetSpaceAccess(first.Workspace, saved.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        first.Unlock(saved.Space);
        var hidden = first.Open(saved.Space, "https://example.com/hidden");
        Sync();

        Assert.True(second.Session.KnownSpace(saved.Space).Settings.RequiresAuthentication);
        Assert.DoesNotContain(hidden, second.TabsElsewhere);
        Assert.DoesNotContain(first.Records.Concat(cloud), record => record.Id == hidden);
        Assert.All(first.Records.Where(record => record.SpaceId == saved.Space), record => Assert.Equal(SyncRecordKind.Space, record.Kind));

        first.Send(new SetSpaceAccess(first.Workspace, saved.Space, SpaceAccessPolicy.Open));
        Sync();

        Assert.False(second.Session.KnownSpace(saved.Space).Settings.RequiresAuthentication);
        Assert.Contains(hidden, second.TabsElsewhere);
        Assert.Equal(first.Shared(), second.Shared());
    }

    /// Taking what iCloud holds keeps a Space locked here, which is nowhere else.
    [Fact]
    public void ReplacingWithTheCloudKeepsALockedSpace() {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var device = new SyncedDevice(saved.Document, clock);
        device.Send(new SetSpaceAccess(device.Workspace, saved.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        var (arrived, profile) = (Guid.NewGuid(), device.Session.KnownSpace(saved.Space).OwnProfileId);

        device.Send(new ReplaceWithCloudRecords([CloudSpace(arrived, Guid.NewGuid(), 5), CloudSpace(saved.Space, profile, 5)]));
        Assert.Contains(device.Session.KnownSpace(saved.Space).Tabs, tab => tab.Id == saved.Tab);
        Assert.NotNull(device.Session.Space(arrived));

        device.Send(new ReplaceWithCloudRecords([]));
        Assert.Contains(device.Session.KnownSpace(saved.Space).Tabs, tab => tab.Id == saved.Tab);
    }

    /// Opening, closing and reordering open tabs on one device leaves the
    /// other's alone. Saving one shares it, and opening it again takes it back.
    [Fact]
    public void AnOpenTabStaysOnItsDeviceUntilItIsSaved() {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var mac = new SyncedDevice(saved.Document, clock);
        using var phone = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        mac.Send(new NameSyncDevice("Studio", "macstudio"));
        phone.Link(mac);
        var (onMac, onPhone) = (mac.Open(saved.Space, "https://example.com/mac"), phone.Open(saved.Space, "https://example.com/phone"));
        phone.Link(mac);

        Assert.Equal([onMac], mac.OpenTabs);
        Assert.Equal([onPhone], phone.OpenTabs);
        Assert.Equal(("Studio", "macstudio"), phone.Named(onMac));
        phone.Send(new CloseTab(phone.Workspace, phone.Window, saved.Space, onPhone));
        phone.Link(mac);
        Assert.Equal([onMac], mac.OpenTabs);
        Assert.Empty(mac.TabsElsewhere);

        mac.Send(new MoveTab(mac.Workspace, saved.Space, onMac, TabPlacement.Saved, null, null, LeavesSplit: true));
        phone.Link(mac);
        Assert.Contains(phone.Session.KnownSpace(saved.Space).Tabs, tab => tab.Id == onMac && tab.Placement == TabPlacement.Saved);
        Assert.Empty(phone.TabsElsewhere);

        phone.Send(new MoveTab(phone.Workspace, saved.Space, onMac, TabPlacement.Current, null, null, LeavesSplit: true));
        phone.Link(mac);
        Assert.Equal([onMac], phone.OpenTabs);
        Assert.Empty(mac.OpenTabs);
        Assert.Equal([onMac], mac.TabsElsewhere);
    }

    /// Before devices owned their open tabs, every device held them all. Each
    /// tab goes to the device that used it last, stays where it is until that
    /// one says so, and none is lost.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void ATabEveryDeviceHeldGoesToTheOneThatUsedItLast(bool bothUpdated) {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        var (macs, phones) = (Fixed(9_501), Fixed(9_502));
        var tabs = saved.Document["session"]!["spaces"]![0]!["tabs"]!.AsArray();
        foreach (var tab in new[] { macs, phones })
            tabs.Add(new JsonObject {
                ["id"] = SwiftId(tab),
                ["title"] = "Page",
                ["url"] = $"https://example.com/{tab:N}",
                ["symbol"] = "globe",
                ["placement"] = "current",
                ["lastActivatedAt"] = StoredSessionCodec.Seconds(Start) - 60
            });
        var (macId, phoneId) = (Fixed(9_503), Fixed(9_504));
        JsonObject Journal(Guid device) {
            var staged = JsonNode.Parse(NativeSyncJournal.Fresh(device)
                .Stage(saved.Document["session"]!.DeepClone().AsObject(), SyncDeletionReason.Superseded, StoredSessionCodec.Seconds(Start)).Read())!.AsObject();
            foreach (var record in staged["records"]!.AsArray()) {
                var writer = Guid.Parse(record!["id"]!["value"]!.GetValue<string>()) == phones ? phoneId : macId;
                record["version"]!["deviceID"] = writer.ToString("D").ToUpperInvariant();
                record["payload"]?["value"]?.AsObject().Remove("openOn");
            }
            return staged;
        }
        using var mac = new SyncedDevice(saved.Document.DeepClone().AsObject(), clock, journal: Journal(macId));
        Assert.Equal(new[] { macs, phones }.Order(), mac.OpenTabs.Order());
        if (!bothUpdated) return;
        using var phone = new SyncedDevice(saved.Document.DeepClone().AsObject(), clock, journal: Journal(phoneId));
        for (int round = 0; round < 3; round++) mac.Link(phone);

        Assert.Equal([macs], mac.OpenTabs);
        Assert.Equal([phones], phone.OpenTabs);
        Assert.Equal([phones], mac.TabsElsewhere);
        Assert.Equal([macs], phone.TabsElsewhere);
        Assert.Equal(mac.Shared(), phone.Shared());
    }

    /// Closing a tab from another device closes it where it is open, once no
    /// window there shows it. One the person goes on using there stays.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ATabClosedFromAnotherDeviceStaysWhileItIsOnScreen(bool browsesOn) {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var showing = new SyncedDevice(saved.Document, clock);
        using var closing = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        var (watched, idle) = (showing.Open(saved.Space, "https://example.com/watched", shows: true), showing.Open(saved.Space, "https://example.com/idle"));
        closing.Link(showing);

        closing.Send(new CloseTabOnOtherDevice(watched));
        closing.Send(new CloseTabOnOtherDevice(idle));
        Assert.Empty(closing.TabsElsewhere);
        for (int round = 0; round < 3; round++) closing.Link(showing);

        Assert.Equal(watched, showing.Shown(saved.Space));
        var open = showing.Session.KnownSpace(saved.Space).Tabs;
        Assert.Contains(open, tab => tab.Id == watched);
        Assert.DoesNotContain(open, tab => tab.Id == idle);

        if (browsesOn) showing.Send(new MoveTab(showing.Workspace, saved.Space, watched, TabPlacement.Pinned, null, null, LeavesSplit: true));
        showing.Send(new ShowTab(showing.Window, saved.Space, saved.Tab));
        for (int round = 0; round < 3; round++) closing.Link(showing);

        Assert.Equal(browsesOn, showing.Session.KnownSpace(saved.Space).Tabs.Any(tab => tab.Id == watched));
        Assert.Equal(showing.Shared(), closing.Shared());
        Assert.Contains(closing.Session.KnownSpace(saved.Space).ArchivedTabs, archived => archived.Tab.Id == idle);
    }

    /// A tab deleted elsewhere while a window here shows it stays in the
    /// archive of both, though deleting the folder around it moved it meanwhile.
    [Fact]
    public void ATabDeletedElsewhereSettlesThoughItsFolderIsDeletedHere() {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var showing = new SyncedDevice(saved.Document, clock);
        using var deleting = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        var (tab, folder) = (showing.Open(saved.Space, "https://example.com/watched", shows: true), Guid.NewGuid());
        showing.Send(new CreateFolder(showing.Workspace, saved.Space, folder, TabPlacement.Saved, null, "Folder", null, null, [tab], LeavesSplits: true));
        deleting.Link(showing);

        deleting.Send(new DeleteTab(deleting.Workspace, deleting.Window, saved.Space, tab));
        deleting.Link(showing);
        showing.Send(new DeleteFolder(showing.Workspace, saved.Space, folder));
        for (int round = 0; round < 3; round++) deleting.Link(showing);

        Assert.Equal(0, deleting.Link(showing));
        Assert.Equal(showing.Shared(), deleting.Shared());
        Assert.Contains(deleting.Session.KnownSpace(saved.Space).ArchivedTabs, archived => archived.Tab.Id == tab);
    }

    /// A device nobody used for two weeks drops out of the lists, and comes
    /// back with its tabs when it is used again, by showing a tab or moving one.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void AQuietDeviceDropsOutUntilItIsUsedAgain(bool shows) {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var mac = new SyncedDevice(saved.Document, clock);
        using var phone = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        var tab = mac.Open(saved.Space, "https://example.com/mac");
        phone.Link(mac);
        Assert.Equal([tab], phone.TabsElsewhere);

        clock.Now += TimeSpan.FromDays(15);
        Assert.Empty(phone.TabsElsewhere);
        Assert.Equal([tab], mac.OpenTabs);
        if (shows) mac.Send(new ShowTab(mac.Window, saved.Space, tab));
        else mac.Send(new CreateFolder(mac.Workspace, saved.Space, Guid.NewGuid(), TabPlacement.Current, null, "Folder", null, null, [tab], LeavesSplits: true));
        phone.Link(mac);
        Assert.Equal([tab], phone.TabsElsewhere);
    }

    /// One edit a person might make on `device`, noting the pages they opened
    /// and did not delete, and the Spaces they deleted.
    private static void Edit(SyncedDevice device, Random random, Dictionary<Guid, Guid> opened, HashSet<Guid> deletedSpaces) {
        var spaces = device.Session.StayingSpaces;
        var space = spaces[random.Next(spaces.Count)];
        var tabs = space.Tabs.Where(tab => !tab.IsStartPage).ToArray();
        var tab = tabs.Length > 0 ? tabs[random.Next(tabs.Length)] : null;
        var folder = space.Folders.Count > 0 ? space.Folders[random.Next(space.Folders.Count)] : null;
        switch (random.Next(16)) {
            case 0 or 1 or 2:
                opened[device.Open(space.Id, $"https://example.com/{random.Next(1000)}", shows: random.Next(2) == 0)] = space.Id;
                break;
            case 3 when tab is not null:
                device.Send(new CloseTab(device.Workspace, device.Window, space.Id, tab.Id));
                break;
            case 4 when tab is not null:
                device.Send(new DeleteTab(device.Workspace, device.Window, space.Id, tab.Id));
                opened.Remove(tab.Id);
                break;
            case 5 when tab is not null:
                var places = new[] { TabPlacement.Pinned, TabPlacement.Saved, TabPlacement.Current };
                device.Send(new MoveTab(device.Workspace, space.Id, tab.Id, places[random.Next(3)], null, null, LeavesSplit: true));
                break;
            case 6:
                device.Send(new SetSpaceIdentity(device.Workspace, space.Id, $"Space {random.Next(100)}", "star", SpaceAccent.Rose));
                break;
            case 7:
                device.Send(new ReorderSpaces(device.Workspace, [.. device.Session.Spaces.Select(other => other.Id).Order()]));
                break;
            case 8:
                var created = Guid.NewGuid();
                device.Send(new CreateSpace(device.Workspace, device.Window, created));
                opened[device.Open(created, "https://example.com/new")] = created;
                break;
            case 9 when spaces.Count > 2:
                device.DeleteSpace(space.Id);
                deletedSpaces.Add(space.Id);
                break;
            case 10:
                device.Send(new CreateFolder(device.Workspace, space.Id, Guid.NewGuid(),
                    random.Next(2) == 0 ? TabPlacement.Saved : TabPlacement.Current, null, "Folder", null, null, tab is null ? [] : [tab.Id], LeavesSplits: true));
                break;
            case 12 when folder is not null:
                device.Send(new RenameFolder(device.Workspace, space.Id, folder.Id, $"Folder {random.Next(100)}"));
                break;
            case 13 when folder is not null:
                device.Send(new CollapseFolder(device.Workspace, space.Id, folder.Id, !folder.IsCollapsed));
                break;
            case 14 when folder is not null:
                device.Send(new DeleteFolder(device.Workspace, space.Id, folder.Id));
                break;
            case 15 when folder is not null && tab is not null:
                device.Send(new MoveTab(device.Workspace, space.Id, tab.Id, folder.Location, folder.Id, null, LeavesSplit: true));
                break;
            case 11 when tab is not null:
                device.Send(new ShowTab(device.Window, space.Id, tab.Id));
                break;
        }
    }

    #endregion
}
