using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Ad blocking holds for every Space alike: the level it blocks at, the
/// lists that level turns on, and the sites where it blocks nothing, which the
/// device store keeps when they were turned off from a persistent Space. It
/// keeps the lists the person added and their own filters too, including the
/// rules Block Element adds per site.
public sealed partial class BrowserContractsTests {
    /// A list added as text is kept across launches under its own title or the
    /// file's, and its text goes with it. Text without a rule is refused.
    [Fact]
    public void AListAddedAsTextIsKeptUntilItIsRemoved() {
        using var directory = new StorageDirectory();
        var (titled, untitled) = (Guid.NewGuid(), Guid.NewGuid());
        string Kept(Guid id) => Path.Combine(directory.Path, "ContentFilter", "lists", $"custom-{id:N}.txt");
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            foreach (var junk in new[] { "", "! only a comment\n", "<!DOCTYPE html>\n<p>Not found</p>" })
                Assert.IsType<FilterListTextInvalid>(Assert.Throws<Rejected>(() =>
                    app.Send(new AddFilterListText(Guid.NewGuid(), "Junk", junk))).Rejection);
            Assert.Empty(app.Query(new GetFilterLists()).CustomLists);
            app.Send(new AddFilterListText(titled, "file name", "! Title: Mine\n||mine-ads.example^\n"));
            app.Send(new AddFilterListText(untitled, "file name", "||more-ads.example^"));
        }
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            var lists = app.Query(new GetFilterLists()).CustomLists;
            Assert.Equal([(titled, "Mine"), (untitled, "file name")], lists.Select(list => (list.List.Id, list.Title)));
            Assert.All(lists, list => Assert.Equal(FilterListHealth.Current, list.Health));
            Assert.All(lists, list => Assert.Null(list.List.Url));
            Assert.Equal("||more-ads.example^", File.ReadAllText(Kept(untitled)));
            app.Send(new RemoveCustomFilterList(untitled));
            Assert.False(File.Exists(Kept(untitled)));
        }
    }

    /// A list added as text is nowhere else, so neither a state that does not
    /// read nor an edit the device kept half of loses its rules.
    [Theory]
    [InlineData("state")]
    [InlineData("entry")]
    [InlineData("edit")]
    public void AListAddedAsTextOutlivesWhatTheDeviceKeptOfIt(string damaged) {
        using var directory = new StorageDirectory();
        var id = Guid.NewGuid();
        string folder = Path.Combine(directory.Path, "ContentFilter"), state = Path.Combine(folder, "state.json");
        // Both caches survive a new build. An edit may have replaced the
        // text just before the previous launch ended, leaving the old digest.
        const string page = "https://www.youtube.com/";
        const string rules = "youtube.com##.old\n||before.example^";
        const string edited = "youtube.com##ytd-rich-section-renderer\n||shorts.example^";
        string previous;
        {
            var (app, _, spaces) = DeviceApp(directory);
            using var disposal = app;
            app.Send(new AddFilterListText(id, "Mine", rules));
            var query = new DocumentCosmetics(SpaceId(spaces[0]!), page, page, First: true, [], [], []);
            Assert.True(SpinWait.SpinUntil(() => !app.Query(query).Pending, TimeSpan.FromSeconds(30)));
            Assert.Contains(".old", app.Query(query).Style);
            Assert.True(SpinWait.SpinUntil(() => app.Query(new ContentRuleLists()).Identifiers.Count > 0, TimeSpan.FromSeconds(30)));
            previous = Assert.Single(app.Query(new ContentRuleLists()).Identifiers);
        }
        bool changed = damaged == "edit";
        if (changed) File.WriteAllText(Path.Combine(folder, "lists", $"custom-{id:N}.txt"), edited);
        else File.WriteAllText(state, damaged == "state" ? "{" : File.ReadAllText(state).Replace("\"digest\":\"", "\"digest\":0,\"was\":\"", StringComparison.Ordinal));
        {
            var (app, _, spaces) = DeviceApp(directory);
            using var disposal = app;
            var space = SpaceId(spaces[0]!);
            var list = Assert.Single(app.Query(new GetFilterLists()).CustomLists);
            Assert.True(list.List.IsOn);
            Assert.Equal(FilterListHealth.Current, list.Health);
            Assert.Equal(changed ? edited : rules, app.Query(new GetFilterListText(id)));
            var slot = app.ContentFilterSlot();
            var query = new DocumentCosmetics(space, page, page, First: true, [], [], []);
            Assert.True(SpinWait.SpinUntil(() => !app.Query(query).Pending, TimeSpan.FromSeconds(30)));
            Assert.Contains(changed ? "ytd-rich-section-renderer" : ".old", app.Query(query).Style);
            Assert.Equal(!changed, FilterLibraryTests.SlotBlocks(slot, "https://before.example/ad.js", page));
            if (!changed) return;
            Assert.True(FilterLibraryTests.SlotBlocks(slot, "https://shorts.example/ad.js", page));
            Assert.DoesNotContain(".old", app.Query(query).Style);
            Assert.Contains("ytd-rich-section-renderer", app.Query(new PageScriptlets(space, page, page)).Isolated);
            Assert.True(SpinWait.SpinUntil(() => app.Query(new ContentRuleLists()).Identifiers.Any(value => value != previous),
                TimeSpan.FromSeconds(30)));
            var source = app.Query(new ContentRuleListSource(Assert.Single(app.Query(new ContentRuleLists()).Identifiers)));
            Assert.Contains("shorts", File.ReadAllText(source.Path!));
        }
    }

    [Fact]
    public void ASiteTurnedOffHoldsInEverySpaceAndTheDeviceKeepsIt() {
        using var directory = new StorageDirectory();
        var site = new SiteOrigin("https", "news.example", 443);
        var other = new SiteOrigin("https", "shop.example", 443);
        Guid space, otherSpace;
        var listId = Guid.NewGuid();
        {
            var (app, _, spaces) = DeviceApp(directory);
            using var disposal = app;
            space = SpaceId(spaces[0]!);
            otherSpace = SpaceId(spaces[1]!);
            Assert.True(app.Query(new ContentBlockingApplies(space, site)));

            var changed = Assert.Single(app.Send(new SetSiteContentBlocking(space, site, Blocks: false)).OfType<SiteContentBlockingChanged>());
            Assert.Equal([new SiteContentBlocking(space, site)], changed.Sites);
            Assert.False(app.Query(new ContentBlockingApplies(space, site)));
            Assert.True(app.Query(new ContentBlockingApplies(space, other)));
            Assert.False(app.Query(new ContentBlockingApplies(otherSpace, site)));
            Assert.Empty(app.Send(new SetSiteContentBlocking(space, site, Blocks: false)));
            Assert.Empty(app.Send(new SetSiteContentBlocking(otherSpace, site, Blocks: false)));
            Assert.IsType<InvalidSiteOrigin>(Refusal(app, new SetSiteContentBlocking(space, new SiteOrigin("https", "", 443), false)));
            app.Send(new SetFilterList(FilterList.EasyListCookie, IsOn: true));
            var added = Assert.Single(app.Send(new AddCustomFilterList(listId, "https://lists.example/mine.txt")).OfType<FilterListsChanged>());
            Assert.Equal("https://lists.example/mine.txt", Assert.Single(added.Lists.CustomLists).List.Url);
            Assert.Empty(app.Send(new AddCustomFilterList(Guid.NewGuid(), "https://lists.example/mine.txt")).OfType<FilterListsChanged>());
            Assert.IsType<FilterListAddressInvalid>(Refusal(app, new AddCustomFilterList(Guid.NewGuid(), "file:///etc/hosts")));
            Assert.IsType<FilterListAddressInvalid>(Refusal(app, new AddCustomFilterList(Guid.NewGuid(), "http://lists.example/plain.txt")));
            app.Send(new SetCustomFilters("||own-ads.example^"));
            Assert.IsType<CustomFiltersTooLarge>(Refusal(app, new SetCustomFilters(new string('x', Device.MaximumCustomFiltersBytes + 1))));
        }
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            Assert.Equal([new SiteContentBlocking(space, site)], app.Query(new GetSiteContentBlocking()));
            Assert.False(app.Query(new ContentBlockingApplies(space, site)));
            Assert.False(app.Query(new ContentBlockingApplies(otherSpace, site)));
            var lists = app.Query(new GetFilterLists());
            Assert.True(lists.Lists.Single(state => state.List == FilterList.EasyListCookie).IsOn);
            Assert.Equal(new CustomFilterList(listId, "https://lists.example/mine.txt", IsOn: true, Name: null, Summary: null,
                FilterListGroup.Custom), Assert.Single(lists.CustomLists).List);
            Assert.Equal("||own-ads.example^", lists.CustomFilters);
            // Block Element adds a site's rule once; showing the site's elements
            // again removes that site's rules alone.
            app.Send(new BlockElement("https://news.example/story", "div.promo"));
            Assert.Empty(app.Send(new BlockElement("https://news.example/other", " div.promo ")).OfType<FilterListsChanged>());
            app.Send(new BlockElement("https://shop.example/", ".banner"));
            Assert.IsType<ElementSelectorInvalid>(Refusal(app, new BlockElement("about:blank", "div")));
            Assert.IsType<ElementSelectorInvalid>(Refusal(app, new BlockElement("https://news.example/", "a##b")));
            Assert.Equal("||own-ads.example^\nnews.example##div.promo\nshop.example##.banner",
                app.Query(new GetFilterLists()).CustomFilters);
            Assert.True(app.Query(new PageBlocksElements("https://news.example/")));
            // Undoing one hide removes its rule alone.
            app.Send(new BlockElement("https://news.example/", "#signup > div"));
            Assert.Equal(["div.promo", "#signup > div"], app.Query(new BlockedElements("https://news.example/a")));
            app.Send(new UnblockElement("https://news.example/", ".banner"));
            app.Send(new UnblockElement("https://news.example/", "#signup > div"));
            Assert.Equal(["div.promo"], app.Query(new BlockedElements("https://news.example/")));
            app.Send(new UnblockElements("https://news.example/"));
            Assert.False(app.Query(new PageBlocksElements("https://news.example/")));
            Assert.Equal("||own-ads.example^\nshop.example##.banner", app.Query(new GetFilterLists()).CustomFilters);
            app.Send(new RemoveCustomFilterList(listId));
            Assert.Empty(app.Query(new GetFilterLists()).CustomLists);

            // Turning it on again from any Space turns it on everywhere.
            app.Send(new SetSiteContentBlocking(otherSpace, site, Blocks: true));
            Assert.True(app.Query(new ContentBlockingApplies(space, site)));
            Assert.Empty(app.Query(new GetSiteContentBlocking()));
        }
    }

    /// A list keeps a choice only while it differs from what it starts as, a
    /// kind's switch turns its recommended lists on alone, and turning
    /// blocking off keeps the lists beneath it.
    [Fact]
    public void ListsAndKindsKeepOnlyWhatDiffersAndOffBlocksNothing() {
        using var directory = new StorageDirectory();
        var site = new SiteOrigin("https", "news.example", 443);
        Guid space, otherSpace;
        {
            var (app, _, spaces) = DeviceApp(directory);
            using var disposal = app;
            space = SpaceId(spaces[0]!);
            otherSpace = SpaceId(spaces[1]!);
            FilterKindState Kind(ContentBlockKind kind) => app.Query(new GetFilterLists()).Kinds.Single(state => state.Kind == kind);
            var lists = app.Query(new GetFilterLists());
            Assert.True(lists.IsOn);
            Assert.False(lists.IsCustomized);
            Assert.All(ContentBlockKind.All, kind => Assert.Equal((kind.IsOnByDefault, false), (Kind(kind).IsOn, Kind(kind).IsCustomized)));
            Assert.True(IsOn(lists, FilterList.EasyList));
            Assert.False(IsOn(lists, FilterList.AdGuardBase));

            // Choosing what a list starts as is no choice.
            Assert.Empty(app.Send(new SetFilterList(FilterList.EasyList, IsOn: true)).OfType<FilterListsChanged>());
            Assert.True(Assert.Single(app.Send(new SetFilterList(FilterList.AdGuardBase, IsOn: true))
                .OfType<FilterListsChanged>()).Lists.IsCustomized);
            Assert.Equal((true, true), (Kind(ContentBlockKind.Ads).IsOn, Kind(ContentBlockKind.Ads).IsCustomized));
            Assert.False(Assert.Single(app.Send(new SetFilterList(FilterList.AdGuardBase, IsOn: false))
                .OfType<FilterListsChanged>()).Lists.IsCustomized);

            foreach (var kind in ContentBlockKind.All) {
                app.Send(new SetFilterKind(kind, IsOn: false));
                Assert.All(kind.Lists, list => Assert.False(IsOn(app.Query(new GetFilterLists()), list)));
                app.Send(new SetFilterKind(kind, IsOn: true));
                Assert.Equal((true, false), (Kind(kind).IsOn, Kind(kind).IsCustomized));
            }
            Assert.False(Assert.Single(app.Send(new ResetFilterLists()).OfType<FilterListsChanged>()).Lists.IsCustomized);
            app.Send(new SetFilterListUpdates(FilterLibrary.IdOf(FilterList.EasyList), UpdatesItself: false));
            Assert.True(Assert.Single(app.Send(new SetFilterListScope(FilterLibrary.IdOf(FilterList.EasyList),
                new(FilterListReach.Only, ["news.example"]))).OfType<FilterListsChanged>()).Lists.IsCustomized);
            var reset = Assert.Single(app.Send(new ResetFilterLists()).OfType<FilterListsChanged>()).Lists;
            Assert.False(reset.IsCustomized);
            Assert.Equal(lists.Lists, reset.Lists);

            // Off blocks nothing in any Space, and keeps the lists beneath it.
            app.Send(new SetFilterList(FilterList.EasyPrivacy, IsOn: false));
            var off = Assert.Single(app.Send(new SetContentBlocking(IsOn: false)).OfType<FilterListsChanged>()).Lists;
            Assert.False(off.IsOn);
            Assert.False(IsOn(off, FilterList.EasyPrivacy));
            Assert.False(app.Query(new ContentBlockingApplies(space, site)));
            Assert.False(app.Query(new ContentBlockingApplies(otherSpace, null)));
            Assert.Equal(CosmeticFilters.None,
                app.Query(new DocumentCosmetics(space, "https://news.example/", "https://news.example/", true, [], [], [])));
            Assert.Equal(DocumentScriptlets.None,
                app.Query(new PageScriptlets(space, "https://news.example/", "https://news.example/")));
        }
        {
            // The device keeps both.
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            Assert.False(app.Query(new GetFilterLists()).IsOn);
            var on = Assert.Single(app.Send(new SetContentBlocking(IsOn: true)).OfType<FilterListsChanged>()).Lists;
            Assert.False(IsOn(on, FilterList.EasyPrivacy));
            Assert.True(app.Query(new ContentBlockingApplies(otherSpace, site)));
            // A Space the core does not know, as while sync replaces one, blocks all the same.
            Assert.True(app.Query(new ContentBlockingApplies(Guid.NewGuid(), site)));
        }
    }

    /// A device an earlier build kept at Strict still blocks what that did, and
    /// so once the store is written anew.
    [Fact]
    public void AStoreKeptAtStrictReadsAsTheListsItTurnedOn() {
        using var directory = new StorageDirectory();
        FilterList[] strict = [FilterList.AdGuardBase, FilterList.EasyListCookie, FilterList.AdGuardPopups, FilterList.AdGuardWidgets,
            FilterList.AdGuardOtherAnnoyances];
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            app.Send(new SetFilterList(FilterList.EasyPrivacy, IsOn: false));
        }
        using (var store = SqliteConnection.Open(directory.File, Sqlite.OpenReadWrite))
            store.Execute("UPDATE device_content_blocking SET level = 'strict'");
        for (int launch = 0; launch < 2; launch++) {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            var lists = app.Query(new GetFilterLists());
            Assert.All(strict, list => Assert.True(IsOn(lists, list)));
            Assert.False(IsOn(lists, FilterList.EasyPrivacy));
            app.Send(new SetFilterList(FilterList.StevosAI, IsOn: true));
        }
    }

    /// A backup puts back everything the person chose, on another device too.
    [Fact]
    public void ABackupRestoresEverythingThePersonChose() {
        using var directory = new StorageDirectory();
        using var other = new StorageDirectory();
        string backup;
        {
            var (app, _, spaces) = DeviceApp(directory);
            using var disposal = app;
            app.Send(new SetFilterList(FilterList.AdGuardBase, IsOn: true));
            app.Send(new SetFilterSchedule(FilterUpdateSchedule.Weekly));
            app.Send(new SetFilterListScope(FilterLibrary.IdOf(FilterList.EasyList), new(FilterListReach.Except, ["skipped.example"])));
            app.Send(new SetCustomFilters("news.example##.promo"));
            var id = Guid.NewGuid();
            app.Send(new AddFilterListText(id, "Mine", "||mine.example^"));
            app.Send(new DescribeCustomFilterList(id, "Home", "What I block", FilterListGroup.Ads));
            app.Send(new SetSiteContentBlocking(SpaceId(spaces[0]!), new SiteOrigin("https", "paused.example", 443), Blocks: false));
            app.Send(new SetFilterListUpdates(id, UpdatesItself: false));
            backup = app.Query(new ExportFilterBackup());
        }
        {
            var (app, _, spaces) = DeviceApp(other);
            using var disposal = app;
            Assert.IsType<FilterBackupInvalid>(Refusal(app, new ImportFilterBackup(SpaceId(spaces[0]!), "||not-a-backup.example^")));
            app.Send(new ImportFilterBackup(SpaceId(spaces[0]!), backup));
            var lists = app.Query(new GetFilterLists());
            Assert.True(IsOn(lists, FilterList.AdGuardBase));
            Assert.Equal((FilterUpdateSchedule.Weekly, "news.example##.promo"), (lists.Schedule, lists.CustomFilters));
            Assert.Equal(new(FilterListReach.Except, ["skipped.example"]), lists.Lists.Single(state => state.List == FilterList.EasyList).Scope);
            var mine = Assert.Single(lists.CustomLists);
            Assert.Equal(("Home", "What I block", FilterListGroup.Ads), (mine.Title, mine.List.Summary, mine.List.Group));
            Assert.False(mine.UpdatesItself);
            Assert.Equal("||mine.example^", app.Query(new GetFilterListText(mine.List.Id)));
            Assert.Equal("paused.example", Assert.Single(app.Query(new GetSiteContentBlocking())).Origin.Host);
        }
    }

    [Fact]
    public void ADeviceWhoseSpacesAllBlockedNothingStartsOff() {
        using var directory = new StorageDirectory();
        {
            // Before blocking held for every Space, each Space chose for
            // itself; here every Space chose Off before the device chose.
            var (app, workspace, _) = DeviceApp(directory);
            using var disposal = app;
            foreach (var each in app.Workspace(workspace).Current.Spaces) {
                var preferences = each.Settings.BrowsingPreferences;
                app.Send(new SetBrowsingPreferences(workspace, each.Id, preferences.CurrentTabCleanup, ContentBlockingPolicy.Off,
                    preferences.DataRetention));
            }
        }
        {
            // Until the persistent Spaces open, the core can only answer that
            // it blocks; opening them announces what they settle on.
            var app = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
            using var disposal = app;
            Assert.True(app.Query(new GetFilterLists()).IsOn);
            var (_, opened) = TestWorkspaces.OpenStored(app);
            Assert.False(Assert.Single(opened.OfType<FilterListsChanged>()).Lists.IsOn);
            Assert.False(app.Query(new GetFilterLists()).IsOn);
            Assert.False(app.Query(new ContentBlockingApplies(Guid.NewGuid(), null)));
            app.Send(new SetContentBlocking(IsOn: true));
        }
        {
            // What the person chose holds, whatever the Spaces once chose.
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            Assert.True(app.Query(new GetFilterLists()).IsOn);
        }
    }

    [Fact]
    public void ASitePrivateBrowsingTurnedOffIsKeptOnceAPersistentSpaceTurnsItOff() {
        using var directory = new StorageDirectory();
        var site = new SiteOrigin("https", "news.example", 443);
        Guid space;
        {
            var (app, _, spaces) = DeviceApp(directory);
            using var disposal = app;
            space = SpaceId(spaces[0]!);
            var privateWorkspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
            var privateSpace = app.Workspace(privateWorkspace).Current.Spaces[0].Id;
            app.Send(new SetSiteContentBlocking(privateSpace, site, Blocks: false));
            Assert.Equal([new SiteContentBlocking(privateSpace, site)], app.Query(new GetSiteContentBlocking()));
            Assert.Empty(app.Send(new SetSiteContentBlocking(privateSpace, site, Blocks: false)));

            var kept = Assert.Single(app.Send(new SetSiteContentBlocking(space, site, Blocks: false)).OfType<SiteContentBlockingChanged>());
            Assert.Equal([new SiteContentBlocking(space, site)], kept.Sites);
            Assert.Empty(app.Send(new SetSiteContentBlocking(privateSpace, site, Blocks: false)));
        }
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            Assert.Equal([new SiteContentBlocking(space, site)], app.Query(new GetSiteContentBlocking()));
        }
    }

    private static bool IsOn(FilterLists lists, FilterList list) => lists.Lists.Single(state => state.List == list).IsOn;

    [Fact]
    public void BlockElementRefusesASelectorThatCouldWriteAnotherRule() {
        using var directory = new StorageDirectory();
        var (app, _, _) = DeviceApp(directory);
        using var disposal = app;
        // A page chooses the selector, so nothing in it may end the rule and
        // start another: a scriptlet, a network rule, another separator.
        string[] hostile = [
            "div\n||ads.example^", "div\u2028||ads.example^", "div\u2029x##+js(set, a, 1)", "div\r*##+js(trusted-set, a, 1)",
            "+js(trusted-set, a, 1)", "^script:has-text(ads)", "div##+js(set, a, 1)", "div#@#.promo", "div#?#.promo",
            "div#$#.promo { display: block }", new string('a', ElementRule.MaximumSelectorLength + 1)
        ];
        foreach (var selector in hostile)
            Assert.IsType<ElementSelectorInvalid>(Refusal(app, new BlockElement("https://news.example/", selector)));
        Assert.Equal("", app.Query(new GetFilterLists()).CustomFilters);
        app.Send(new BlockElement("https://news.example/", new string('a', ElementRule.MaximumSelectorLength)));
        Assert.True(app.Query(new PageBlocksElements("https://news.example/")));
    }

    [Fact]
    public void ExplainBlockedRequestNamesRuleListAndRespectsSiteExemption() {
        using var directory = new StorageDirectory();
        var (app, _, spaces) = DeviceApp(directory);
        using var disposal = app;
        var space = SpaceId(spaces[0]!);
        var site = new SiteOrigin("https", "news.example", 443);

        var blocked = app.Query(new ExplainBlockedRequest(
            space, "https://doubleclick.net/tag.js", "https://news.example/article", BlockedRequestKind.Script));
        Assert.True(blocked.IsBlockingEnabled);
        Assert.False(blocked.IsSiteExempt);
        Assert.True(blocked.ShouldBlock);
        Assert.Equal("block", blocked.Verdict);
        Assert.Equal("||doubleclick.net^$third-party", blocked.MatchedFilter);
        Assert.Equal("Ohm baseline", blocked.MatchedListName);

        app.Send(new SetSiteContentBlocking(space, site, Blocks: false));
        var exempt = app.Query(new ExplainBlockedRequest(
            space, "https://doubleclick.net/tag.js", "https://news.example/article", BlockedRequestKind.Script));
        Assert.True(exempt.IsBlockingEnabled);
        Assert.True(exempt.IsSiteExempt);
        Assert.False(exempt.ShouldBlock);
        Assert.Equal("allow", exempt.Verdict);

        app.Send(new SetSiteContentBlocking(space, site, Blocks: true));
        app.Send(new SetCustomFilters("||custom-ad.example^$script"));
        var custom = app.Query(new ExplainBlockedRequest(
            space, "https://custom-ad.example/a.js", "https://news.example/article", BlockedRequestKind.Script));
        Assert.True(custom.ShouldBlock);
        Assert.Equal("||custom-ad.example^$script", custom.MatchedFilter);
        Assert.Equal("My filters", custom.MatchedListName);
    }
}
