using System.Text;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Static Variables

    private const string Listed = "https://lists.example/one.txt";

    #endregion

    #region Types

    /// What two devices keep the same of the Ad Blocker, as text they compare.
    private static string AdBlocker(SyncedDevice device) {
        var lists = device.App.Filters.States();
        return string.Join('\n', [
            $"{lists.IsOn} {lists.Schedule.Name}", lists.CustomFilters,
            .. lists.Lists.Where(list => !list.List.IsForPhones).Select(list => $"{list.List.Name} {list.IsOn} {list.UpdatesItself} {list.Scope.Reach.Name}"),
            .. lists.CustomLists.Select(list => $"{list.List.Url} {list.List.IsOn} {list.List.Name} {device.App.Filters.Text(list.List.Id)}").Order(StringComparer.Ordinal),
            .. device.App.Device.KeptBlockingSites.Select(site => site.Origin.Host).Order(StringComparer.Ordinal)
        ]);
    }

    /// Exchanges until nothing moves, over the link or the cloud.
    private static void Settle(bool links, List<SyncRecord> cloud, params SyncedDevice[] devices) {
        int moved = 1;
        for (int round = 0; round < 12 && moved > 0; round++) {
            moved = 0;
            foreach (var device in devices) moved += links ? devices.Where(other => other != device).Sum(device.Link) : device.Cloud(cloud);
        }
        Assert.Equal(0, moved);
    }

    #endregion

    #region Actions - Tests

    /// A device nobody set up takes everything the person chose for the Ad
    /// Blocker, over either way: lists by address and by text, their filters,
    /// the schedule, the sites and the switches. A list for phones stays with
    /// phones, and what an address holds never travels.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void TheAdBlockerFollowsThePersonToANewDevice(bool links) {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var mac = new SyncedDevice(saved.Document, clock);
        using var phone = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true, platform: DevicePlatform.Mobile);
        mac.Send(new AddCustomFilterList(Guid.NewGuid(), Listed));
        var texts = Enumerable.Range(0, 4).Select(index => $"! Title: Mine {index}\n||ads{index}.example^\n").ToArray();
        foreach (string text in texts) mac.Send(new AddFilterListText(Guid.NewGuid(), "file", text));
        mac.Send(new SetCustomFilters("example.com##.ad"));
        mac.Send(new SetFilterSchedule(FilterUpdateSchedule.Weekly));
        mac.Send(new SetFilterList(FilterList.AdGuardBase, true));
        mac.Send(new SetFilterList(FilterList.AdGuardMobile, true));
        mac.Send(new SetSiteContentBlocking(saved.Space, new("https", "paused.example", 443), Blocks: false));
        List<SyncRecord> cloud = [];
        Settle(links, cloud, mac, phone);

        Assert.Equal(AdBlocker(mac), AdBlocker(phone));
        var arrived = phone.App.Filters.States();
        Assert.Equal(texts.Order(), arrived.CustomLists.Select(list => phone.App.Filters.Text(list.List.Id)).OfType<string>().Order(StringComparer.Ordinal));
        Assert.Equal(Listed, arrived.CustomLists.Single(list => list.List.Url is not null).List.Url);
        Assert.True(phone.App.Device.FilterChoices.Choices[FilterList.AdGuardBase]);
        Assert.DoesNotContain(FilterList.AdGuardMobile, phone.App.Device.FilterChoices.Choices.Keys);

        phone.Send(new SetFilterList(FilterList.AdGuardMobile, false));
        phone.Send(new SetFilterList(FilterList.AdGuardBase, false));
        Settle(links, cloud, mac, phone);
        Assert.True(mac.App.Device.FilterChoices.Choices[FilterList.AdGuardMobile]);
        Assert.DoesNotContain(FilterList.AdGuardBase, mac.App.Device.FilterChoices.Choices.Keys);
    }

    /// A device that lost the rules of a list added as text takes them back
    /// from what it synced, and removes the list nowhere.
    [Fact]
    public void ALostTextComesBackFromWhatSynced() {
        var clock = new TestClock(Start);
        using var mac = new SyncedDevice(SavedSession().Document, clock);
        using var laptop = new SyncedDevice(SavedSession().Document, clock);
        const string rules = "reddit.com##[pagetype=\"home\"] .main-container";
        mac.Send(new AddFilterListText(Guid.NewGuid(), "Reddit", rules));
        Settle(true, [], mac, laptop);
        var list = Assert.Single(laptop.App.Filters.States().CustomLists).List;
        Assert.Equal(rules, laptop.App.Filters.Text(list.Id));

        laptop.Relaunch(lists => Directory.Delete(lists, recursive: true));
        Settle(true, [], mac, laptop);
        Assert.Equal(rules, laptop.App.Filters.Text(list.Id));
        Assert.Equal(rules, mac.App.Filters.Text(list.Id));
    }

    /// Two devices each set up before they first sync come to have what either
    /// added. What both hold is there once.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void TheFirstSyncAddsAndRemovesNothing(bool links) {
        var clock = new TestClock(Start);
        using var first = new SyncedDevice(SavedSession().Document, clock);
        using var second = new SyncedDevice(SavedSession().Document, clock);
        foreach (var (device, name) in new[] { (first, "first"), (second, "second") }) {
            device.Send(new AddCustomFilterList(Guid.NewGuid(), Listed));
            device.Send(new AddCustomFilterList(Guid.NewGuid(), $"https://lists.example/{name}.txt"));
            device.Send(new AddFilterListText(Guid.NewGuid(), "same", "||both.example^"));
            device.Send(new AddFilterListText(Guid.NewGuid(), name, $"||{name}.example^"));
            device.Send(new SetCustomFilters($"both.example##.ad\n{name}.example##.ad"));
        }
        Settle(links, [], first, second);

        Assert.Equal(AdBlocker(first), AdBlocker(second));
        var lists = first.App.Filters.States();
        Assert.Equal(["https://lists.example/first.txt", Listed, "https://lists.example/second.txt"], lists.CustomLists.Select(list => list.List.Url).OfType<string>().Order(StringComparer.Ordinal));
        Assert.Equal(["||both.example^", "||first.example^", "||second.example^"],
            lists.CustomLists.Select(list => first.App.Filters.Text(list.List.Id)).OfType<string>().Order(StringComparer.Ordinal));
        Assert.Equal(["both.example##.ad", "first.example##.ad", "second.example##.ad"], lists.CustomFilters.Split('\n').Order());
    }

    /// Two devices that changed one list while apart keep both changes, a list
    /// removed on one and changed on the other stays, and one removed where
    /// its last change was seen goes everywhere.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void ChangesMadeApartBothStandAndAChangeOutlastsARemoval(bool links) {
        var clock = new TestClock(Start);
        using var first = new SyncedDevice(SavedSession().Document, clock);
        using var second = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        var (shared, removed, gone) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        foreach (var id in new[] { shared, removed, gone }) first.Send(new AddFilterListText(id, "list", $"||{id:N}.example^"));
        List<SyncRecord> cloud = [];
        Settle(links, cloud, first, second);

        first.Send(new SetFilterListText(shared, $"||{shared:N}.example^\n||from-first.example^"));
        first.Send(new DescribeCustomFilterList(shared, "Renamed", null, FilterListGroup.Custom));
        second.Send(new SetFilterListText(shared, $"||{shared:N}.example^\n||from-second.example^"));
        second.Send(new SetCustomFilterList(shared, false));
        first.Send(new RemoveCustomFilterList(removed));
        second.Send(new SetFilterListText(removed, "||changed.example^"));
        second.Send(new RemoveCustomFilterList(gone));
        Settle(links, cloud, first, second);

        Assert.Equal(AdBlocker(first), AdBlocker(second));
        foreach (var device in new[] { first, second }) {
            var lists = device.App.Device.FilterChoices.CustomLists;
            Assert.Equal(new[] { "||from-first.example^", "||from-second.example^", $"||{shared:N}.example^" }.Order(StringComparer.Ordinal),
                device.App.Filters.Text(shared)!.Split('\n').Order(StringComparer.Ordinal));
            Assert.Equal(("Renamed", false), (lists.Single(list => list.Id == shared).Name, lists.Single(list => list.Id == shared).IsOn));
            Assert.Equal("||changed.example^", device.App.Filters.Text(removed));
            Assert.DoesNotContain(lists, list => list.Id == gone);
        }
    }

    /// Whatever the person sets on three devices and in whatever order they
    /// sync, over either way or both, they come to have the same and stop
    /// sending.
    [Fact]
    public void SettingsConvergeWhateverTheOrder() {
        for (int seed = 0; seed < 12; seed++) {
            var random = new Random(seed);
            var clock = new TestClock(Start);
            SyncedDevice[] devices = [new(SavedSession().Document, clock), new(SavedSession().Document, clock), new(SavedSession().Document, clock)];
            foreach (var device in devices) device.Send(new SetAppPreferences(device.Workspace, AppPreferences.Default));
            List<SyncRecord> cloud = [];
            for (int step = 0; step < 40; step++) {
                var device = devices[random.Next(3)];
                if (random.Next(4) == 0) {
                    if (random.Next(2) == 0) device.Cloud(cloud);
                    else if (devices[random.Next(3)] is var other && other != device) device.Link(other);
                }
                if (random.Next(15) == 0) device.Relaunch();
                var custom = device.App.Device.FilterChoices.CustomLists;
                var list = custom.Count > 0 ? custom[random.Next(custom.Count)] : null;
                switch (random.Next(10)) {
                    case 0: device.Send(new AddCustomFilterList(Guid.NewGuid(), $"https://lists.example/{random.Next(4)}.txt")); break;
                    case 1: device.Send(new AddFilterListText(Guid.NewGuid(), "text", $"||{random.Next(6)}.example^")); break;
                    case 2 when list is not null: device.Send(new RemoveCustomFilterList(list.Id)); break;
                    case 3 when list is not null: device.Send(new SetCustomFilterList(list.Id, !list.IsOn)); break;
                    case 4 when list is { Url: null }: device.Send(new SetFilterListText(list.Id, $"||{random.Next(6)}.example^\n||{step}.example^")); break;
                    case 5: device.Send(new SetCustomFilters(string.Join('\n', Enumerable.Range(0, random.Next(4)).Select(_ => $"{random.Next(9)}.example##.ad")))); break;
                    case 6: device.Send(new SetFilterList(FilterList.All[random.Next(FilterList.All.Count)], random.Next(2) == 0)); break;
                    case 7: device.Send(new SetContentBlocking(random.Next(2) == 0)); break;
                    case 8: device.Send(new SetLinkBehavior(LinkBehavior.All[random.Next(LinkBehavior.All.Count)], random.Next(2) == 0)); break;
                    case 9: device.Send(new SetAppPreferences(device.Workspace, AppPreferences.Default with { ConfirmsQuit = random.Next(2) == 0 })); break;
                }
            }
            int moved = 1;
            for (int round = 0; round < 16 && moved > 0; round++)
                moved = devices.Sum(device => device.Cloud(cloud) + devices.Where(other => other != device).Sum(device.Link));
            Assert.True(moved == 0, $"seed {seed}: the devices never stop sending");
            foreach (var device in devices) {
                Assert.True(AdBlocker(devices[0]) == AdBlocker(device), $"seed {seed}:\n{AdBlocker(devices[0])}\n\n{AdBlocker(device)}");
                Assert.Equal(devices[0].App.Device.Links, device.App.Device.Links);
                Assert.Equal(devices[0].App.Device.PersistentPreferences(), device.App.Device.PersistentPreferences());
            }
            foreach (var device in devices) device.Dispose();
        }
    }

    /// The settings that are about the person follow, a later choice stands,
    /// one put back is put back everywhere, and one that is about the device
    /// alone stays.
    [Fact]
    public void WhatIsAboutThePersonFollowsAndWhatIsAboutTheDeviceStays() {
        var clock = new TestClock(Start);
        using var first = new SyncedDevice(SavedSession().Document, clock);
        using var second = new SyncedDevice(SavedSession().Document, clock);
        foreach (var device in new[] { first, second }) {
            device.Send(new RestoreSearchCatalog("en", "US"));
            device.Send(new KeepPlatformSettings([]));
            device.Send(new SetAppPreferences(device.Workspace, AppPreferences.Default));
        }
        first.Send(new SetAppPreferences(first.Workspace, AppPreferences.Default with { ConfirmsQuit = true, NewTabPosition = NewTabPosition.Bottom }));
        first.Send(new ChooseDefaultSearch(BuiltInSearchProvider.DuckDuckGo.Name));
        first.Send(new SetLinkBehavior(LinkBehavior.CleansCopiedLinks, false));
        first.Send(new AssignShortcut(ShortcutCommand.All[0], new("j", false, ShortcutModifiers.Command | ShortcutModifiers.Option | ShortcutModifiers.Shift)));
        first.Send(new KeepPlatformSettings([new(PlatformSetting.Theme, null, "dark"), new(PlatformSetting.StartPageDeviceTabs, false, null)]));
        first.Send(new SetDefaultPageZoom(1.5));
        first.App.SettleSync();
        second.App.Send(new MergePeerSyncRecords(first.Records.Where(record => record.Kind.IsSetting).ToArray()));
        var arrived = second.App.Drain().OfType<PlatformSettingsArrived>().Single().Values;

        Assert.True(second.App.Device.PersistentPreferences()!.ConfirmsQuit);
        Assert.Equal(NewTabPosition.Top, second.App.Device.PersistentPreferences()!.NewTabPosition);
        Assert.Equal(BuiltInSearchProvider.DuckDuckGo.Name, second.App.Device.SearchCatalog.Default.Name);
        Assert.False(second.App.Device.Links.CleansCopiedLinks);
        Assert.True(second.App.Device.ShortcutOverrides.IsCustomized);
        Assert.Equal([new(PlatformSetting.Theme, null, "dark"), new(PlatformSetting.StartPageDeviceTabs, false, null)], arrived.OrderBy(value => value.Text is null));
        Assert.Equal(1, second.App.Device.Pages.DefaultZoom);

        second.Send(new SetAppPreferences(second.Workspace, AppPreferences.Default));
        Settle(links: true, [], first, second);
        Assert.False(first.App.Device.PersistentPreferences()!.ConfirmsQuit);
        Assert.Equal(1.5, first.App.Device.Pages.DefaultZoom);
    }

    /// What agents may do, and where their programs and keys are, never syncs:
    /// the platform's list of settings is the only way out for one it keeps.
    [Fact]
    public void WhatAgentsMayDoNeverSyncs() {
        string[] never = ["trust", "fullAccess", "computer", "cli", "vault", "workspace", "approved", "notif", "hosting", "deviceLink", "toolbar", "tabLayout"];
        Assert.DoesNotContain(PlatformSetting.All, setting => never.Any(word => setting.Name.Contains(word, StringComparison.OrdinalIgnoreCase)));
    }

    /// A part kept off a device neither leaves nor arrives there, nothing is
    /// deleted anywhere, and it catches up once it is on again.
    [Fact]
    public void APartKeptOffADeviceStaysAsItIsOnBoth() {
        var clock = new TestClock(Start);
        var saved = SavedSession();
        using var first = new SyncedDevice(saved.Document, clock);
        using var second = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        first.Send(new AddCustomFilterList(Guid.NewGuid(), Listed));
        Settle(links: true, [], first, second);
        var before = second.Shared();

        foreach (var part in SyncPart.All) second.Send(new SetSyncPart(part, Syncs: false));
        first.Send(new SetCustomFilters("first.example##.ad"));
        first.Send(new SetSpaceIdentity(first.Workspace, saved.Space, "Renamed", "star", SpaceAccent.Rose));
        second.Send(new AddCustomFilterList(Guid.NewGuid(), "https://lists.example/second.txt"));
        Settle(links: true, [], first, second);
        Assert.Empty(second.Records);
        Assert.Equal(before, second.Shared());
        Assert.Equal("", second.App.Device.FilterChoices.CustomFilters);
        Assert.Single(first.App.Device.FilterChoices.CustomLists);

        // What iCloud holds replaces only what this device syncs.
        second.Send(new ReplaceWithCloudRecords([]));
        Assert.Equal(before, second.Shared());

        foreach (var part in SyncPart.All) second.Send(new SetSyncPart(part, Syncs: true));
        Settle(links: true, [], first, second);
        Assert.Equal(first.Shared(), second.Shared());
        Assert.Equal(AdBlocker(first), AdBlocker(second));
        Assert.Equal(2, first.App.Device.FilterChoices.CustomLists.Count);
    }

    /// A long text travels in records every way takes, one line changed in it
    /// sends the piece it is in, and iCloud lets go of what no list names.
    [Fact]
    public void ALongTextSendsOnlyThePieceThatChanged() {
        var clock = new TestClock(Start);
        using var first = new SyncedDevice(SavedSession().Document, clock);
        using var second = new SyncedDevice(UntouchedSession().Document, clock, isUnused: true);
        var lines = Enumerable.Range(0, 14_000).Select(index => $"site{index}.example##.реклама").ToArray();
        first.Send(new SetCustomFilters(string.Join('\n', lines)));
        List<SyncRecord> cloud = [];
        first.Cloud(cloud);
        Assert.InRange(cloud.Where(record => record.Kind.IsSetting).Sum(record => record.Body.Length), 450_000, 524_288);
        Assert.All(cloud, record => Assert.InRange(record.Body.Length, 0, 128 * 1024));

        lines[8_000] = "changed.example##.ad";
        first.Send(new SetCustomFilters(string.Join('\n', lines)));
        int held = cloud.Count;
        first.Cloud(cloud);
        var sent = cloud.Skip(held).ToList();
        Assert.Equal([SyncRecordKind.FilterText, SyncRecordKind.AdBlockerSetting], sent.Select(record => record.Kind));
        Assert.Single(first.App.Query(new PendingUploads()).Removals);

        // The list arrives before the pieces of its text, and waits for them.
        var settings = cloud.Where(record => record.Kind == SyncRecordKind.AdBlockerSetting).TakeLast(1).ToArray();
        second.App.Send(new MergeSyncRecords(settings));
        second.App.Drain();
        Assert.Equal("", second.App.Device.FilterChoices.CustomFilters);
        second.Relaunch();
        second.App.Send(new MergeSyncRecords([.. cloud.Where(record => record.Kind == SyncRecordKind.FilterText)]));
        second.App.Drain();
        Assert.Equal(string.Join('\n', lines), second.App.Device.FilterChoices.CustomFilters);
    }

    /// A setting a newer build knows is kept and passed on as it is, and
    /// changes nothing here.
    [Fact]
    public void ASettingFromANewerBuildIsPassedOnUntouched() {
        var clock = new TestClock(Start);
        using var device = new SyncedDevice(SavedSession().Document, clock);
        var entry = SettingEntry.Set("app/somethingNew", new() { ["is"] = new System.Text.Json.Nodes.JsonObject { ["odd"] = 1 } }, new(7, Guid.NewGuid()), held: null);
        var record = new SyncRecord(SyncRecordKind.Setting, entry.Id, entry.Id, entry.Version, 1, Encoding.UTF8.GetBytes(entry.Encoded().ToJsonString()), false);
        device.App.Send(new MergePeerSyncRecords([record]));
        device.App.Drain();
        device.Relaunch();

        var kept = device.Records.Single(kept => kept.Id == entry.Id);
        Assert.Equal(record.Version, kept.Version);
        Assert.Equal(record.Body, kept.Body);
    }

    #endregion
}
