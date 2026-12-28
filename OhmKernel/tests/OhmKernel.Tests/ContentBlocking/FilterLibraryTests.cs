using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// What the device subscribes to, when each list is downloaded again, and what
/// each engine enforces from them: the content rules WebKit compiles, and the
/// filter and hiding rules Chromium checks. A wrong answer blocks nothing, or
/// too much, without anything on screen saying so.
public sealed partial class FilterLibraryTests {
    private static readonly DateTimeOffset Start = new(2026, 11, 7, 12, 0, 0, TimeSpan.Zero);

    /// What a person who chose nothing but these has chosen.
    private static FilterPreferences Chosen(IReadOnlyDictionary<FilterList, bool>? choices = null,
        IReadOnlyList<CustomFilterList>? customLists = null, string customFilters = "", bool cleansCopiedLinks = false,
        FilterUpdateSchedule? schedule = null) =>
        new(BlocksContent: true, choices ?? new Dictionary<FilterList, bool>(), customLists ?? [], customFilters, cleansCopiedLinks,
            schedule ?? FilterUpdateSchedule.Automatic, new HashSet<Guid>(), new Dictionary<Guid, FilterListScope>());

    private sealed class Library {
        public readonly TestClock Clock = new(Start);
        public readonly Dictionary<FilterList, bool> Choices = [];
        public readonly List<CustomFilterList> CustomLists = [];
        public string CustomFilters = "";
        public readonly BlockingCollection<ContentRuleListSet> Announced = new();
        public readonly FilterLibrary Filters;
        /// How many times the filter documents hide by was replaced.
        public int FiltersReplaced;

        public Library(IReadOnlyList<string>? languages = null, DevicePlatform? platform = null, string? resourcesDigest = null) {
            Filters = new(null, platform ?? DevicePlatform.Desktop, languages ?? ["en-US"], () => Chosen(Choices, CustomLists, CustomFilters), change => {
                if (change is ContentRuleListsChanged changed) Announced.Add(changed.Lists);
                if (change is CosmeticFiltersChanged) Interlocked.Increment(ref FiltersReplaced);
            }, Clock, resourcesDigest: resourcesDigest);
        }

        /// The rules announced next, which a worker converts.
        public ContentRuleListSet NextRules() {
            Assert.True(Announced.TryTake(out var rules, TimeSpan.FromSeconds(30)), "No content rules were announced.");
            return rules!;
        }

        public IReadOnlyList<JsonNode> Rules(string identifier) {
            var list = Filters.Source(identifier);
            return [.. JsonNode.Parse(list.Source ?? File.ReadAllText(list.Path!))!.AsArray().Select(rule => rule!)];
        }
    }

    private static string Action(JsonNode rule) => rule["action"]!["type"]!.GetValue<string>();

    /// The check the Chromium engine calls with the slot's address.
    [LibraryImport("ohm_content_filter")]
    private static unsafe partial int ohm_content_filter_slot_check(nint slot,
        ContentFilterLibrary.Request* request, ContentFilterLibrary.Decision* decision);

    internal static unsafe bool SlotBlocks(nint slot, string url, string page) {
        byte[] urlBytes = Encoding.UTF8.GetBytes(url), pageBytes = Encoding.UTF8.GetBytes(page);
        ContentFilterLibrary.Decision decision = default;
        fixed (byte* urlPointer = urlBytes)
        fixed (byte* pagePointer = pageBytes) {
            var request = new ContentFilterLibrary.Request {
                Url = new() { Bytes = urlPointer, Length = (nuint)urlBytes.Length },
                SourceUrl = new() { Bytes = pagePointer, Length = (nuint)pageBytes.Length },
                Kind = (byte)ContentFilter.RequestKind.Script,
                Method = (byte)ContentFilter.RequestMethod.Get
            };
            Assert.Equal(ContentFilterLibrary.Ok, ohm_content_filter_slot_check(slot, &request, &decision));
        }
        return decision.Verdict == ContentFilterLibrary.Block;
    }

    [Fact]
    public void ConditionalBlocksResolveForThePlatformAndTheHeaderSaysWhenAListExpires() {
        var text = new FilterListText("""
            [Adblock Plus 2.0]
            ! Title: Sample
            ! Expires: 5 days (update frequency)
            ||always.example^
            !#if env_safari
            ||safari.example^
            !#if !env_mobile
            ||desktop-safari.example^
            !#else
            ||mobile-safari.example^
            !#endif
            !#else
            ||not-safari.example^
            !#endif
            !#if (env_chromium || env_edge) && !false
            ||chromium.example^
            !#endif
            !#if cap_html_filtering
            example.com##^script
            !#endif
            !#include filters-2026.txt
            """);

        string desktop = text.Resolved(new HashSet<string> { "env_safari" });
        Assert.Equal(["||always.example^", "||safari.example^", "||desktop-safari.example^"],
            desktop.Split('\n', StringSplitOptions.RemoveEmptyEntries).Where(line => line.StartsWith("||", StringComparison.Ordinal)));
        Assert.Contains("||mobile-safari.example^", text.Resolved(new HashSet<string> { "env_safari", "env_mobile" }));
        Assert.Contains("||chromium.example^", text.Resolved(new HashSet<string> { "env_chromium" }));
        Assert.Contains("||not-safari.example^", text.Resolved(new HashSet<string> { "env_chromium" }));
        Assert.DoesNotContain("!#include", desktop);
        Assert.DoesNotContain("^script", desktop);
        Assert.Equal(TimeSpan.FromDays(5), text.Expiry());
        Assert.Equal(TimeSpan.FromHours(8), new FilterListText("! Expires: 8 hours\n||a.example^").Expiry());
        Assert.Null(new FilterListText("! Expires: 40 days\n||a.example^").Expiry());
        Assert.Null(new FilterListText("||a.example^\n! Expires: 1 day").Expiry());
    }

    [Fact]
    public void RegionalListsFollowTheLanguagesUntilThePersonChooses() {
        var german = new Library(["de-DE", "en-US"]);
        bool IsOn(Library library, FilterList list) => library.Filters.States().Lists.Single(state => state.List == list).IsOn;

        Assert.True(IsOn(german, FilterList.AdGuardGerman));
        Assert.True(IsOn(german, FilterList.EasyList));
        Assert.False(IsOn(german, FilterList.AdGuardFrench));
        Assert.False(IsOn(german, FilterList.EasyListCookie));
        Assert.False(IsOn(new Library(["en-GB"]), FilterList.AdGuardGerman));

        german.Choices[FilterList.AdGuardGerman] = false;
        german.Choices[FilterList.EasyListCookie] = true;
        Assert.False(IsOn(german, FilterList.AdGuardGerman));
        Assert.True(IsOn(german, FilterList.EasyListCookie));
        Assert.DoesNotContain(german.Filters.Due(), fetch => fetch.Id == FilterLibrary.IdOf(FilterList.AdGuardGerman));
    }

    [Fact]
    public void ListsAreDueUntilDownloadedThenWhenTheyExpireAndFailuresBackOff() {
        var library = new Library();
        var due = library.Filters.Due();
        Assert.Equal([.. FilterList.All.Where(library.Filters.StartsOn).Select(FilterLibrary.IdOf), FilterLibrary.ResourcesId], due.Select(fetch => fetch.Id));
        Assert.Equal(FilterLibrary.PublishedResourcesUrl, due[^1].Url);
        Assert.All(due, fetch => Assert.Null(fetch.EntityTag));
        // What was handed out is not handed out again at once.
        Assert.Empty(library.Filters.Due());

        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "! Expires: 1 day\n||ads.example^", "\"v1\"", null);
        library.Filters.Failed(FilterLibrary.IdOf(FilterList.EasyPrivacy));
        library.Clock.Now = Start + TimeSpan.FromMinutes(31);
        var retried = library.Filters.Due();
        Assert.Contains(retried, fetch => fetch.Id == FilterLibrary.IdOf(FilterList.EasyPrivacy));
        Assert.DoesNotContain(retried, fetch => fetch.Id == FilterLibrary.IdOf(FilterList.EasyList));
        Assert.True(library.Filters.States().Lists.Single(state => state.List == FilterList.EasyPrivacy).Health == FilterListHealth.Failing);

        // A list that asks for a day is kept at least twelve hours and asked
        // for again within a tenth past its day, with its validators.
        library.Clock.Now = Start + TimeSpan.FromHours(23);
        Assert.DoesNotContain(library.Filters.Due(), fetch => fetch.Id == FilterLibrary.IdOf(FilterList.EasyList));
        library.Clock.Now = Start + TimeSpan.FromHours(27);
        var again = Assert.Single(library.Filters.Due(), fetch => fetch.Id == FilterLibrary.IdOf(FilterList.EasyList));
        Assert.Equal("\"v1\"", again.EntityTag);

        library.Filters.NotModified(FilterLibrary.IdOf(FilterList.EasyList));
        Assert.Equal(library.Clock.Now, library.Filters.States().Lists.Single(state => state.List == FilterList.EasyList).UpdatedAt);
        // A copy too large to use is refused; the one the device holds stays.
        var held = library.Filters.States().Lists.Single(state => state.List == FilterList.EasyList).UpdatedAt;
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), new string('x', FilterLibrary.MaximumListBytes + 1),
            null, null);
        var refused = library.Filters.States().Lists.Single(state => state.List == FilterList.EasyList);
        Assert.Equal(FilterListHealth.TooLarge, refused.Health);
        Assert.Equal(held, refused.UpdatedAt);
    }

    /// The person's schedule decides when a list is due again, or never; one
    /// the device lacks still arrives, and Update Now still asks for all.
    [Fact]
    public void ListsUpdateAsOftenAsThePersonSays() {
        var schedule = FilterUpdateSchedule.Manual;
        var clock = new TestClock(Start);
        var filters = new FilterLibrary(null, DevicePlatform.Desktop, ["en-US"], () => Chosen(schedule: schedule), _ => { }, clock);
        var id = FilterLibrary.IdOf(FilterList.EasyList);
        bool IsDue() => filters.Due().Any(fetch => fetch.Id == id);
        Assert.True(IsDue());
        filters.Fetched(id, "! Expires: 1 day\n||ads.example^", null, null);
        clock.Now += TimeSpan.FromDays(60);
        Assert.False(IsDue());
        Assert.True(filters.RefreshAll());
        Assert.True(IsDue());
        filters.Fetched(id, "! Expires: 1 day\n||ads.example^", null, null);
        schedule = FilterUpdateSchedule.Weekly;
        filters.Reschedule();
        clock.Now += TimeSpan.FromDays(6);
        Assert.False(IsDue());
        clock.Now += TimeSpan.FromDays(2);
        Assert.True(IsDue());
    }

    /// A list applies where the person says alone, whatever sites its rules name.
    [Theory]
    [InlineData("except", "||ads.example^", "||ads.example^$domain=~news.example")]
    [InlineData("except", "||ads.example^$script", "||ads.example^$script,domain=~news.example")]
    [InlineData("except", "||ads.example^$domain=other.example", "||ads.example^$domain=other.example")]
    [InlineData("except", "||ads.example^$domain=news.example|other.example", "||ads.example^$domain=other.example")]
    [InlineData("except", "||ads.example^$domain=news.example", null)]
    [InlineData("except", "/ad[0-9]$/", "/ad[0-9]$/$domain=~news.example")]
    [InlineData("except", "##.ad", "~news.example##.ad")]
    [InlineData("except", "www.news.example,other.example##.ad", "other.example##.ad")]
    [InlineData("except", "example#@#.ad", "example,~news.example#@#.ad")]
    [InlineData("only", "||ads.example^$script", "||ads.example^$script,domain=news.example")]
    [InlineData("only", "||ads.example^$domain=other.example", null)]
    [InlineData("only", "||ads.example^$domain=~sub.news.example", "||ads.example^$domain=news.example|~sub.news.example")]
    [InlineData("only", "##.ad", "news.example##.ad")]
    [InlineData("only", "live.news.example,other.example##+js(set, a, 1)", "live.news.example##+js(set, a, 1)")]
    [InlineData("only", "! Title: Mine", "! Title: Mine")]
    public void AListAppliesOnTheWebsitesItIsKeptTo(string reach, string rule, string? scoped) =>
        Assert.Equal(scoped, new FilterListScope(FilterListReach.Named(reach)!, ["https://www.News.example/today"]).Normalized().Scoped(rule));

    /// A hosts file blocks the hosts it names, and nothing else it says.
    [Fact]
    public void AHostsFileBlocksItsHosts() {
        var text = new FilterListText("# A hosts file\n127.0.0.1 localhost\n0.0.0.0 ads.example # an ad host\n127.0.0.1\ttrack.example\n0.0.0.0 0.0.0.0\n");
        Assert.Equal(["# A hosts file", "||ads.example^", "||track.example^"],
            text.Resolved(new HashSet<string>()).Split('\n', StringSplitOptions.RemoveEmptyEntries));
    }

    /// Each line Ohm can't use is named with why, and no line it can.
    [Fact]
    public void ProblemsNameTheLinesThatCannotBeUsed() {
        var problems = ContentFilter.ProblemsIn("""
            ! My rules
            ||ads.example^$third-party
            news.example##.promo:has-text(Ad)
            news.example##.a[
            ||ads.example^$nonsense
            hide the ads please
            news.example##^script:has-text(ads)
            0.0.0.0 ads.example
            """);
        Assert.Equal([(4, FilterProblemKind.Selector), (5, FilterProblemKind.Option), (6, FilterProblemKind.Unreadable),
            (7, FilterProblemKind.Unsupported)], problems.Select(problem => (problem.Line, problem.Kind)));
    }

    /// What only a missing list names is not blocked, and without the
    /// resources no scriptlet runs, so what the device never had is asked for
    /// again within minutes, and a list at its mirror as soon as its source
    /// fails.
    [Fact]
    public void WhatTheDeviceNeverHadIsAskedForAtItsMirrorAtOnceAndAgainWithinMinutes() {
        var library = new Library();
        string? Asked(FilterList list) => library.Filters.Due().SingleOrDefault(fetch => fetch.Id == FilterLibrary.IdOf(list))?.Url;
        for (int round = 0; round < 10; round++) {
            Assert.Equal(FilterList.EasyList.Source, Asked(FilterList.EasyList));
            library.Filters.Failed(FilterLibrary.IdOf(FilterList.EasyList));
            Assert.Equal(FilterList.EasyList.Mirror, Asked(FilterList.EasyList));
            // A web page in the list's place is no list.
            library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "<!doctype html><title>Sign in</title>", null, null);
            Assert.Null(library.Filters.States().Lists.Single(state => state.List == FilterList.EasyList).UpdatedAt);
            Assert.Null(Asked(FilterList.EasyList));
            library.Clock.Now += round == 0 ? TimeSpan.FromMinutes(1) : TimeSpan.FromMinutes(5);
        }
        // The mirror's validators say nothing of the source's copy.
        library.Filters.Due();
        library.Filters.Failed(FilterLibrary.IdOf(FilterList.EasyList));
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "||ads.example^", "\"mirror\"", "yesterday");
        library.Clock.Now += TimeSpan.FromDays(30);
        var again = Assert.Single(library.Filters.Due(), fetch => fetch.Id == FilterLibrary.IdOf(FilterList.EasyList));
        Assert.Equal((FilterList.EasyList.Source, null, null), (again.Url, again.EntityTag, again.LastModified));
    }

    /// A list still on its way never holds back the ones that arrived, and
    /// documents already open hear of the filter that holds them.
    [Fact]
    public void ASlowListNeverHoldsBackTheOthersAndOpenDocumentsHearOfEachFilter() {
        var library = new Library();
        const string page = "https://news.example/story";
        CosmeticFilters Ask() => library.Filters.Cosmetics(page, first: true, [], [], []);
        Ask();
        CompiledEngine(library.Filters);
        library.Filters.Due();
        int before = library.FiltersReplaced;
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "news.example##sponsored-post", null, null);
        Assert.True(SpinWait.SpinUntil(() => library.FiltersReplaced > before, TimeSpan.FromSeconds(30)));
        Assert.Equal("sponsored-post{display:none!important}\n", Ask().Style);
        // The site's own rules also hide from the document's start; what every site gets does not.
        Assert.Contains("sponsored-post", library.Filters.Scriptlets(page).Isolated, StringComparison.Ordinal);
        Assert.Equal("", library.Filters.Scriptlets("https://other.example/").Isolated);
    }

    [Fact]
    public void TheBaselineBlocksUntilListsArriveAndEveryCompiledListEndsWithTheExceptions() {
        var library = new Library();
        // The baseline converts on a worker as the library starts: until then
        // there are no rules, and after it the baseline is what is in force.
        var before = library.Filters.Rules();
        var baseline = library.NextRules();
        Assert.True(before.Identifiers.Count == 0 || before == baseline);
        Assert.Equal(baseline, library.Filters.Rules());
        var baselineRules = library.Rules(Assert.Single(baseline.Identifiers));
        Assert.Contains(baselineRules, rule => Action(rule) == "block"
            && rule["trigger"]!["url-filter"]!.GetValue<string>().Contains("doubleclick", StringComparison.Ordinal));

        // Enough rules for two compiled lists, exceptions that undo rules
        // wherever those rules land, a generic and a site hiding rule, and a
        // hiding rule of the person's own.
        library.CustomFilters = "news.example##.own-box";
        var list = new StringBuilder("! Title: Large\n");
        for (int index = 0; index < 150_000; index++) list.Append("||host").Append(index).Append(".example^\n");
        list.Append("@@||host1.example/allowed^\n@@||host149999.example/allowed^\n##.generic-ad\nnews.example##.site-ad\n");
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), list.ToString(), null, null);
        var rules = library.NextRules();

        Assert.Equal(2, rules.Identifiers.Count);
        Assert.All([.. baseline.Identifiers, .. rules.Identifiers],
            identifier => Assert.StartsWith(FilterLibrary.IdentifierPrefix, identifier, StringComparison.Ordinal));
        Assert.Equal("app.ohm.browser.content-filter.", FilterLibrary.IdentifierPrefix);
        Assert.DoesNotContain(baseline.Identifiers[0], rules.Identifiers);
        var compiled = rules.Identifiers.Select(library.Rules).ToList();
        Assert.All(compiled, rulesOfList => Assert.InRange(rulesOfList.Count, 1, 150_000));
        // A compiled list holds twice the rules it once did, within WebKit's bound.
        Assert.InRange(compiled[0].Count, 70_001, FilterLibrary.RulesPerList);
        int exceptions = compiled[0].Count(rule => Action(rule) == "ignore-previous-rules");
        Assert.True(exceptions >= 2);
        Assert.All(compiled, rulesOfList => {
            Assert.All(rulesOfList.TakeLast(exceptions), rule => Assert.Equal("ignore-previous-rules", Action(rule)));
            Assert.DoesNotContain(rulesOfList.SkipLast(exceptions), rule => Action(rule) == "ignore-previous-rules");
        });
        Assert.Equal(150_001 + baselineRules.Count(rule => Action(rule) != "ignore-previous-rules"), compiled.Sum(rulesOfList => rulesOfList.Count - exceptions));
        Assert.Throws<Rejected>(() => library.Filters.Source(baseline.Identifiers[0]));
        // The lists' hiding goes through the cosmetic bridge, the sites' own
        // included, never into the compiled lists, where each hiding rule is
        // weighed on every load a page makes; the person's own stays.
        var hiding = compiled.SelectMany(rulesOfList => rulesOfList).Where(rule => Action(rule) == "css-display-none").ToList();
        Assert.Equal(".own-box", Assert.Single(hiding)["action"]!["selector"]!.GetValue<string>());

        // Turning the list off brings back the baseline rules.
        library.Choices[FilterList.EasyList] = false;
        library.Filters.SubscriptionsChanged();
        Assert.Single(library.NextRules().Identifiers);
    }

    [Fact]
    public void TheCompiledFilterReachesTheSlotAndAnswersWhatADocumentHidesAndCollapses() {
        var library = new Library();
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), """
            ! Title: Chromium
            ||ads.example^
            @@||ads.example/allowed^
            !#if env_chromium
            ||chromium-ads.example^
            ##.chromium-only
            !#endif
            !#if env_safari
            ||safari-ads.example^
            ##.safari-only
            !#endif
            ##.ad-banner
            ###sponsor
            news.example##.site-ad
            news.example#@#.ad-banner
            news.example#?#.card:has-text(Advertisement)
            news.example##.promo:style(height: 0)
            """, null, null);

        // A page's first ask compiles the filter on a worker, before any
        // engine asks for the slot; the slot it then makes holds it from the
        // start.
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (library.Filters.Cosmetics("https://other.example/", true, ["ad-banner"], [], []).Style.Length == 0) {
            Assert.True(DateTime.UtcNow < deadline, "The filter never compiled.");
            Thread.Sleep(20);
        }
        nint slot = library.Filters.SlotAddress();
        Assert.NotEqual(0, slot);
        Assert.True(SlotBlocks(slot, "https://ads.example/tag.js", "https://other.example/"));
        Assert.Equal(slot, library.Filters.SlotAddress());
        Assert.False(SlotBlocks(slot, "https://ads.example/allowed/tag.js", "https://other.example/"));
        Assert.True(SlotBlocks(slot, "https://chromium-ads.example/tag.js", "https://other.example/"));
        Assert.False(SlotBlocks(slot, "https://safari-ads.example/tag.js", "https://other.example/"));
        Assert.True(SlotBlocks(slot, "https://doubleclick.net/tag.js", "https://other.example/"));

        // Style rules: the generic rules for what the document shows, less the
        // site's exceptions, and the site's own rules on the first ask only.
        var elsewhere = library.Filters.Cosmetics("https://other.example/", first: true,
            ["ad-banner", "chromium-only", "safari-only", "article"], ["sponsor"], []);
        Assert.True(elsewhere.Blocks);
        Assert.Contains(".ad-banner{display:none!important}", elsewhere.Style);
        Assert.Contains(".chromium-only{display:none!important}", elsewhere.Style);
        Assert.Contains("#sponsor{display:none!important}", elsewhere.Style);
        Assert.DoesNotContain(".safari-only", elsewhere.Style);
        Assert.DoesNotContain(".article", elsewhere.Style);
        Assert.DoesNotContain(".site-ad", elsewhere.Style);
        Assert.Empty(elsewhere.Procedural);

        var onSite = library.Filters.Cosmetics("https://news.example/story", first: true, ["ad-banner"], [], []);
        Assert.Contains(".site-ad{display:none!important}", onSite.Style);
        Assert.DoesNotContain(".ad-banner", onSite.Style);
        Assert.Contains(onSite.Procedural, filter => filter.Contains("has-text", StringComparison.Ordinal)
            && filter.Contains("Advertisement", StringComparison.Ordinal));
        Assert.Contains(".promo{height: 0}", onSite.Style);
        var later = library.Filters.Cosmetics("https://news.example/story", first: false, [], [], []);
        Assert.Equal("", later.Style);
        Assert.Empty(later.Procedural);

        // Elements whose loads the filter blocks collapse.
        var collapsed = library.Filters.Cosmetics("https://news.example/story", first: false, [], [],
            [new PageResource(PageResourceKind.Frame, "https://ads.example/frame.html"),
             new PageResource(PageResourceKind.Image, "https://ads.example/allowed/pixel.png"),
             new PageResource(PageResourceKind.Image, "https://cdn.example/photo.jpg")]);
        Assert.Equal(["https://ads.example/frame.html"], collapsed.Collapse);
    }

    [Fact]
    public void TheFilterCompilesOnlyOnceAPageOrAnEngineAsksForIt() {
        string folder = Directory.CreateTempSubdirectory("ohm-filters-").FullName;
        var announced = new BlockingCollection<ContentRuleListSet>();
        var filters = new FilterLibrary(folder, DevicePlatform.Desktop, ["en-US"],
            () => Chosen(),
            change => {
                if (change is ContentRuleListsChanged changed) announced.Add(changed.Lists);
            }, new TestClock(Start));
        string saved = Path.Combine(folder, "ContentFilter", "engine");
        bool Compiled() => Directory.Exists(saved) && Directory.EnumerateFiles(saved, "*.dat").Any();
        try {
            // The content rules convert, and again as a list arrives, while
            // nothing asks for the filter, which a launch to the Start Page
            // then never compiles nor holds.
            filters.Rules();
            Assert.True(announced.TryTake(out _, TimeSpan.FromSeconds(30)), "The baseline never converted.");
            filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "||ads.example^\n##.ad-banner\n", null, null);
            Assert.True(announced.TryTake(out _, TimeSpan.FromSeconds(30)), "The list never converted.");
            Assert.False(Compiled());

            // A page's first ask compiles it.
            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
            while (filters.Cosmetics("https://other.example/", true, ["ad-banner"], [], []).Style.Length == 0) {
                Assert.True(DateTime.UtcNow < deadline, "The filter never compiled.");
                Thread.Sleep(20);
            }
            Assert.True(Compiled());

            // A launch whose lists changed blocks with the rules converted
            // last at once, while the new ones convert.
            var last = filters.Rules();
            var relaunched = new FilterLibrary(folder, DevicePlatform.Desktop, ["en-US"],
                () => Chosen(customFilters: "||own.example^"),
                change => {
                    if (change is ContentRuleListsChanged changed) announced.Add(changed.Lists);
                }, new TestClock(Start));
            Assert.NotEmpty(last.Identifiers);
            Assert.Equal(last, relaunched.Rules());
            Assert.True(announced.TryTake(out var next, TimeSpan.FromSeconds(30)), "The changed lists never converted.");
            Assert.NotEqual(last, next);
            relaunched.Stop();
        } finally {
            filters.Stop();
            Directory.Delete(folder, recursive: true);
        }
    }

    [Fact]
    public void AListThePersonAddedAndTheirOwnFiltersApplyLikeAnyList() {
        var library = new Library();
        var added = new CustomFilterList(Guid.NewGuid(), "https://lists.example/mine.txt", IsOn: true, Name: null, Summary: null, FilterListGroup.Custom);
        library.CustomLists.Add(added);
        var due = library.Filters.Due();
        Assert.Contains(due, fetch => fetch.Id == added.Id && fetch.Url == added.Url);
        var state = Assert.Single(library.Filters.States().CustomLists);
        Assert.Equal("lists.example", state.Title);

        // One with more rules than the core takes is too large to use.
        library.Filters.Fetched(added.Id, string.Concat(Enumerable.Repeat("||x.example^\n", FilterLibrary.MaximumListRules + 1)),
            null, null);
        Assert.Equal(FilterListHealth.TooLarge, Assert.Single(library.Filters.States().CustomLists).Health);
        library.Filters.Fetched(added.Id, "! Title: Mine\n||mine-ads.example^\n", null, null);
        Assert.Equal("Mine", Assert.Single(library.Filters.States().CustomLists).Title);
        Assert.Equal(FilterListHealth.Current, Assert.Single(library.Filters.States().CustomLists).Health);
        library.CustomFilters = "||own-ads.example^\nnews.example##.own-box";
        library.Filters.SubscriptionsChanged();

        nint slot = library.Filters.SlotAddress();
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (!SlotBlocks(slot, "https://own-ads.example/tag.js", "https://other.example/")) {
            Assert.True(DateTime.UtcNow < deadline, "The person's own filters never reached the filter.");
            Thread.Sleep(20);
        }
        Assert.True(SlotBlocks(slot, "https://mine-ads.example/tag.js", "https://other.example/"));
        Assert.Contains(".own-box{display:none!important}",
            library.Filters.Cosmetics("https://news.example/", first: true, [], [], []).Style);

        // Turned off, the added list stops applying; removed, it goes.
        library.CustomLists[0] = added with { IsOn = false };
        library.Filters.SubscriptionsChanged();
        while (SlotBlocks(slot, "https://mine-ads.example/tag.js", "https://other.example/")) {
            Assert.True(DateTime.UtcNow < deadline + TimeSpan.FromSeconds(30), "The list turned off kept applying.");
            Thread.Sleep(20);
        }
        Assert.DoesNotContain(library.Filters.Due(), fetch => fetch.Id == added.Id);
        library.CustomLists.Clear();
        library.Filters.SubscriptionsChanged();
        Assert.Empty(library.Filters.States().CustomLists);
    }

    /// A list added as text, without an address, applies like any list and is
    /// never asked for.
    [Fact]
    public void AListAddedAsTextAppliesAndIsNeverDue() {
        var id = Guid.NewGuid();
        var library = new Library();
        library.CustomLists.Add(new(id, Url: null, IsOn: true, Name: null, Summary: null, FilterListGroup.Custom));
        const string text = "\uFEFF! Title: Café\r\n||mine-ads.example^\n";
        library.Filters.Keep(id, "Mine", text);
        Assert.Equal(text, library.Filters.Text(id));
        library.Filters.SubscriptionsChanged();
        Assert.DoesNotContain(library.Filters.Due(), fetch => fetch.Id == id);
        nint slot = library.Filters.SlotAddress();
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (!SlotBlocks(slot, "https://mine-ads.example/tag.js", "https://other.example/")) {
            Assert.True(DateTime.UtcNow < deadline, "The list added as text never reached the filter.");
            Thread.Sleep(20);
        }
    }

    [Fact]
    public void ScriptletsRunFromTheResourcesTheFilterLoads() {
        const string resources = """
            [{"name":"set-constant.js","aliases":["set.js"],"kind":{"mime":"application/javascript"},
              "content":"ZnVuY3Rpb24gc2V0Q29uc3RhbnQoYSwgYikgeyBpZiAoc2NyaXB0bGV0V29ybGQgIT09ICdwYWdlJykgcmV0dXJuOyB3aW5kb3dbYV0gPSBiOyB9"}]
            """;
        var library = new Library(resourcesDigest: DigestOf(resources));
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "news.example##+js(set, adsOff, true)\n||ads.example^",
            null, null);
        Assert.Equal("", library.Filters.Scriptlets("https://news.example/").Page);
        library.Filters.Fetched(FilterLibrary.ResourcesId, resources, null, null);
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (!library.Filters.Scriptlets("https://news.example/").Page.Contains("setConstant(", StringComparison.Ordinal)) {
            Assert.True(DateTime.UtcNow < deadline, "The scriptlets never came with the resources.");
            Thread.Sleep(20);
        }
        Assert.Contains("adsOff", library.Filters.Scriptlets("https://news.example/").Page);
        Assert.Equal("", library.Filters.Scriptlets("https://other.example/").Page);
    }

    /// A filter that restyles what a plain selector matches is a style rule,
    /// which says `!important` as the lists write it, on every engine and from
    /// the document's start; one CSS can't express stays the bridge's to apply.
    [Fact]
    public void FiltersThatRestyleApplyAsStyleRules() {
        var library = new Library();
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), """
            news.example##.result-ad:style(position: absolute !important; top: -9999px !important;)
            news.example##.card:has-text(Ad):style(opacity: 0 !important)
            """, null, null);
        CompiledEngine(library.Filters);
        const string page = "https://news.example/";
        const string rule = ".result-ad{position: absolute !important; top: -9999px !important;}";
        var answer = library.Filters.Cosmetics(page, first: true, [], [], []);
        Assert.Equal(rule + "\n", answer.Style);
        Assert.Contains("has-text", Assert.Single(answer.Procedural), StringComparison.Ordinal);
        Assert.Contains(".result-ad{position: absolute", library.Filters.Scriptlets(page).Isolated, StringComparison.Ordinal);
    }

    /// The engine answers every world's scriptlets as one script. Each runs in
    /// its own world alone, and a world with none of its own gets no script.
    [Fact]
    public void ScriptletsRunInTheWorldTheirResourcesName() {
        const string resources = """
            [{"name":"set-constant.js","aliases":["set.js"],"kind":{"mime":"application/javascript"},
              "content":"ZnVuY3Rpb24gc2V0Q29uc3RhbnQoYSwgYikgeyBpZiAoc2NyaXB0bGV0V29ybGQgIT09ICdwYWdlJykgcmV0dXJuOyB3aW5kb3dbYV0gPSBiOyB9"},
             {"name":"remove-node-text.js","aliases":["rmnt.js"],"kind":{"mime":"application/javascript"},
              "content":"ZnVuY3Rpb24gcmVtb3ZlTm9kZVRleHQoYSwgYikgeyBpZiAoc2NyaXB0bGV0V29ybGQgIT09ICdpc29sYXRlZCcpIHJldHVybjsgfQ=="}]
            """;
        var library = new Library(resourcesDigest: DigestOf(resources));
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList),
            "both.example##+js(set, adsOff, true)\nboth.example,isolated.example##+js(rmnt, script, ads)", null, null);
        library.Filters.Fetched(FilterLibrary.ResourcesId, resources, null, null);
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (library.Filters.Scriptlets("https://both.example/") == DocumentScriptlets.None) {
            Assert.True(DateTime.UtcNow < deadline, "The scriptlets never came with the resources.");
            Thread.Sleep(20);
        }
        var both = library.Filters.Scriptlets("https://both.example/");
        Assert.Contains("const scriptletWorld = 'page';", both.Page);
        Assert.Contains("const scriptletWorld = 'isolated';", both.Isolated);
        var isolated = library.Filters.Scriptlets("https://isolated.example/");
        Assert.Equal("", isolated.Page);
        Assert.Contains("removeNodeText(", isolated.Isolated);
    }

    /// XHR response scriptlets must not cache `null` when a page reads
    /// `xhr.response` before `readyState` reaches 4 for non-string types such
    /// as `json` and `arraybuffer`, while still pruning promoted entries once
    /// the response completes.
    [Fact]
    public void XhrResponseScriptletDoesNotCacheNullBeforeReadyStateFour() {
        const string jsc = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc";
        const string scriptlet = """
            function jsonPruneXhrResponse(rawPrunePaths = '') {
            if (scriptletWorld !== 'page') { return; }
            const xhrInstances = new WeakMap();
            self.XMLHttpRequest = class extends self.XMLHttpRequest {
                open(method, url, ...args) {
                    xhrInstances.set(this, { method, url });
                    return super.open(method, url, ...args);
                }
                get response() {
                    const innerResponse = super.response;
                    const xhrDetails = xhrInstances.get(this);
                    if (xhrDetails === undefined) { return innerResponse; }
                    const responseLength = typeof innerResponse === 'string'
                        ? innerResponse.length
                        : undefined;
                    if (xhrDetails.lastResponseLength !== responseLength) {
                        xhrDetails.response = undefined;
                        xhrDetails.lastResponseLength = responseLength;
                    }
                    if (xhrDetails.response !== undefined) { return xhrDetails.response; }
                    if (innerResponse?.data?.entries && rawPrunePaths === 'data.entries[-].promoted') {
                        innerResponse.data.entries = innerResponse.data.entries.filter(entry => !entry.promoted);
                    }
                    return (xhrDetails.response = innerResponse);
                }
            };
            }
            """;
        string resources = new JsonArray(new JsonObject {
            ["name"] = "json-prune-xhr-response.js",
            ["aliases"] = new JsonArray(),
            ["kind"] = new JsonObject { ["mime"] = "application/javascript" },
            ["content"] = Convert.ToBase64String(Encoding.UTF8.GetBytes(scriptlet))
        }).ToJsonString();
        var library = new Library(resourcesDigest: DigestOf(resources));
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList),
            "x.com##+js(json-prune-xhr-response, data.entries[-].promoted)", null, null);
        library.Filters.Fetched(FilterLibrary.ResourcesId, resources, null, null);
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (library.Filters.Scriptlets("https://x.com/NASA/status/1").Page.Length == 0) {
            Assert.True(DateTime.UtcNow < deadline, "The scriptlets never came with the resources.");
            Thread.Sleep(20);
        }
        string pageScript = library.Filters.Scriptlets("https://x.com/NASA/status/1").Page;
        Assert.Contains("if ( this.readyState !== 4 ) { return innerResponse; }", pageScript, StringComparison.Ordinal);

        if (!File.Exists(jsc)) return;
        string harness = """
            const self = globalThis;
            class NativeXHR {
                constructor() { this.readyState = 0; this.responseType = ''; }
                open(m, u) { this.readyState = 1; }
                get response() {
                    if (this.responseType === 'json') {
                        return this.readyState < 4 ? null : { data: { entries: [{ id: 1 }, { id: 2, promoted: true }] } };
                    }
                    if (this.responseType === 'arraybuffer') {
                        return this.readyState < 4 ? null : new ArrayBuffer(4);
                    }
                    return '';
                }
            }
            globalThis.XMLHttpRequest = NativeXHR;
            """ + pageScript + """
            const x = new XMLHttpRequest();
            x.responseType = 'json';
            x.open('GET', 'https://x.com/i/api/graphql/abc/TweetDetail');
            x.readyState = 3;
            const early = x.response;
            x.readyState = 4;
            const done = x.response;
            const b = new XMLHttpRequest();
            b.responseType = 'arraybuffer';
            b.open('GET', 'https://x.com/i/api/graphql/abc/UserTweets');
            b.readyState = 3;
            const earlyBuf = b.response;
            b.readyState = 4;
            const doneBuf = b.response;
            print(JSON.stringify({ early, ids: done?.data?.entries?.map(e => e.id), earlyBuf, bufLen: doneBuf?.byteLength }));
            """;
        var start = new System.Diagnostics.ProcessStartInfo(jsc) {
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        start.ArgumentList.Add("-e");
        start.ArgumentList.Add(harness);
        using var process = System.Diagnostics.Process.Start(start)!;
        string output = process.StandardOutput.ReadToEnd().Trim();
        string error = process.StandardError.ReadToEnd().Trim();
        Assert.True(process.WaitForExit(10_000) && process.ExitCode == 0, $"jsc failed: {output} {error}");
        Assert.Equal("""{"early":null,"ids":[1],"earlyBuf":null,"bufLen":4}""", output);
    }

    /// Scriptlets run code in pages, so the core loads resources only with the
    /// digest it pins, and a copy with any other is refused and fetched again.
    [Fact]
    public void ResourcesOtherThanThePinnedOnesAreRefused() {
        const string resources = """
            [{"name":"set-constant.js","aliases":["set.js"],"kind":{"mime":"application/javascript"},
              "content":"ZnVuY3Rpb24gc2V0Q29uc3RhbnQoYSwgYikgeyBpZiAoc2NyaXB0bGV0V29ybGQgIT09ICdwYWdlJykgcmV0dXJuOyB3aW5kb3dbYV0gPSBiOyB9"}]
            """;
        var library = new Library(resourcesDigest: DigestOf(resources));
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "news.example##+js(set, adsOff, true)", null, null);
        library.Filters.Fetched(FilterLibrary.ResourcesId, resources.Replace("adsOff", "other", StringComparison.Ordinal) + " ",
            null, null);
        Thread.Sleep(500);
        Assert.Equal("", library.Filters.Scriptlets("https://news.example/").Page);
        library.Clock.Now += TimeSpan.FromDays(1);
        var again = Assert.Single(library.Filters.Due(), fetch => fetch.Id == FilterLibrary.ResourcesId);
        Assert.Null(again.EntityTag);
    }

    /// uBlock keeps some scriptlets for trusted lists: the catalog's lists may
    /// run them, a list the person added and their own filters may not.
    [Fact]
    public void OnlyTheCatalogsListsRunTrustedScriptlets() {
        const string resources = """
            [{"name":"trusted-set-constant.js","aliases":["trusted-set.js"],"kind":{"mime":"application/javascript"},
              "content":"ZnVuY3Rpb24gdHJ1c3RlZFNldChhLCBiKSB7IGlmIChzY3JpcHRsZXRXb3JsZCAhPT0gJ3BhZ2UnKSByZXR1cm47IHdpbmRvd1thXSA9IGI7IH0=","permission":1}]
            """;
        var library = new Library(resourcesDigest: DigestOf(resources));
        var added = new CustomFilterList(Guid.NewGuid(), "https://lists.example/mine.txt", IsOn: true, Name: null, Summary: null, FilterListGroup.Custom);
        library.CustomLists.Add(added);
        library.CustomFilters = "own.example##+js(trusted-set, fromOwn, 1)";
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "chosen.example##+js(trusted-set, fromChosen, 1)",
            null, null);
        library.Filters.Fetched(added.Id, "added.example##+js(trusted-set, fromAdded, 1)", null, null);
        library.Filters.Fetched(FilterLibrary.ResourcesId, resources, null, null);
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (!library.Filters.Scriptlets("https://chosen.example/").Page.Contains("fromChosen", StringComparison.Ordinal)) {
            Assert.True(DateTime.UtcNow < deadline, "The catalog's trusted scriptlet never ran.");
            Thread.Sleep(20);
        }
        Assert.DoesNotContain("fromAdded", library.Filters.Scriptlets("https://added.example/").Page);
        Assert.DoesNotContain("fromOwn", library.Filters.Scriptlets("https://own.example/").Page);
    }

    [Fact]
    public void ProtectedPagesUseOnlyCatalogCopiesFetchedByTheNativeHost() {
        const string resources = """
            [{"name":"set-constant.js","aliases":["set.js"],"kind":{"mime":"application/javascript"},
              "content":"ZnVuY3Rpb24gc2V0Q29uc3RhbnQoYSwgYikgeyBpZiAoc2NyaXB0bGV0V29ybGQgIT09ICdwYWdlJykgcmV0dXJuOyB3aW5kb3dbYV0gPSBiOyB9"}]
            """;
        const string page = "https://news.example/";
        const string catalogText = "news.example##+js(set, fromCatalog, true)";
        var library = new Library(resourcesDigest: DigestOf(resources));
        var filters = library.Filters;
        foreach (var list in FilterList.All) library.Choices[list] = list == FilterList.EasyList;
        var catalogId = FilterLibrary.IdOf(FilterList.EasyList);
        var custom = new CustomFilterList(catalogId, "https://lists.example/unreviewed.txt", IsOn: true, Name: null, Summary: null, FilterListGroup.Custom);
        library.CustomLists.Add(custom);
        library.CustomFilters = "news.example##+js(set, fromOwn, true)";
        filters.Fetched(catalogId, catalogText, "\"legacy\"", null);
        filters.Fetched(FilterLibrary.ResourcesId, resources, null, null);

        filters.EnableNativeDownloads(protectsScriptlets: true);
        Assert.Empty(filters.Due());
        var catalog = Assert.Single(filters.DueNative(), item => item.Url == FilterList.EasyList.Source);
        Assert.Null(catalog.EntityTag);
        Assert.False(filters.NotModified(catalog.Id, catalog.Url));
        Assert.False(filters.Fetched(catalog.Id, "news.example##+js(set, fromInterface, true)", null, null));
        Assert.Empty(filters.Scriptlets(page, protectedPage: true).Page);

        Assert.True(filters.Fetched(custom.Id, "news.example##+js(set, fromCustom, true)", null, null, custom.Url));
        Assert.True(filters.Fetched(catalog.Id, catalogText, "\"native\"", null, catalog.Url));
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        string script;
        while ((script = filters.Scriptlets(page, protectedPage: true).Page).Length == 0) {
            Assert.True(DateTime.UtcNow < deadline, "The host-fetched catalog scriptlet never became available.");
            Thread.Sleep(20);
        }
        Assert.Contains("fromCatalog", script);
        Assert.DoesNotContain("fromInterface", script);
        Assert.DoesNotContain("fromCustom", script);
        Assert.DoesNotContain("fromOwn", script);

        // Memory pressure gives back what the filter remembers of pages but
        // keeps the filter, which has no saved copy to load back from, so the
        // next protected page runs its scriptlets at once.
        var inForce = filters.ProtectedScriptletFilter!;
        Assert.True(inForce.CachedPageCount > 0);
        filters.RelieveMemoryPressure(MemoryPressureLevel.Critical);
        Assert.Equal(0, inForce.CachedPageCount);
        Assert.Contains("fromCatalog", filters.Scriptlets(page, protectedPage: true).Page);
        Assert.Same(inForce, filters.ProtectedScriptletFilter);
        filters.Stop();
    }

    /// The site's rules, its scriptlets and each later ask about what its
    /// elements hide all read one description of the page.
    [Fact]
    public void ScriptletsAndEveryCosmeticAskShareOnePageDescription() {
        var library = new Library();
        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList),
            "##.ad-banner\nnews.example##.site-ad\n||ads.example^", null, null);
        var engine = CompiledEngine(library.Filters);
        const string page = "https://news.example/story";
        int before = engine.NativeResourceLookups;

        Assert.Equal("", library.Filters.Scriptlets(page).Page);
        var first = library.Filters.Cosmetics(page, first: true, ["ad-banner"], [], []);
        Assert.Equal(".site-ad{display:none!important}\n.ad-banner{display:none!important}\n", first.Style);
        var later = library.Filters.Cosmetics(page, first: false, ["ad-banner", "ad-banner"], [],
            [new PageResource(PageResourceKind.Image, "https://ads.example/a.png"),
             new PageResource(PageResourceKind.Image, "https://ads.example/a.png")]);
        Assert.Equal(".ad-banner{display:none!important}\n", later.Style);
        Assert.Equal(["https://ads.example/a.png"], later.Collapse);
        var nothingNew = library.Filters.Cosmetics(page, first: false, [], [], []);
        Assert.True(nothingNew.Blocks);
        Assert.Equal("", nothingNew.Style);
        Assert.Empty(nothingNew.Collapse);
        Assert.Equal(1, engine.NativeResourceLookups - before);
    }

    /// A warning gives back what the filter remembers of pages; a critical
    /// ask gives back the filter itself unless an engine checks requests
    /// against the slot, and the very next ask, a document's first included,
    /// loads it back without compiling and answers in full.
    [Fact]
    public void MemoryPressureGivesBackTheFilterWhichLoadsBackFromItsSavedCopy() {
        const string resources = """
            [{"name":"set-constant.js","aliases":["set.js"],"kind":{"mime":"application/javascript"},
              "content":"ZnVuY3Rpb24gc2V0Q29uc3RhbnQoYSwgYikgeyBpZiAoc2NyaXB0bGV0V29ybGQgIT09ICdwYWdlJykgcmV0dXJuOyB3aW5kb3dbYV0gPSBiOyB9"}]
            """;
        const string page = "https://news.example/";
        string folder = Directory.CreateTempSubdirectory("ohm-filters-").FullName;
        var filters = new FilterLibrary(folder, DevicePlatform.Desktop, ["en-US"],
            () => Chosen(),
            _ => { }, new TestClock(Start), resourcesDigest: DigestOf(resources));
        try {
            filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList),
                "##.ad-banner\nnews.example##.site-ad\nnews.example##+js(set, adsOff, true)\n||ads.example^", null, null);
            filters.Fetched(FilterLibrary.ResourcesId, resources, null, null);
            var engine = CompiledEngine(filters);
            Assert.Contains("adsOff", filters.Scriptlets(page).Page);
            filters.Cosmetics(page, first: true, ["ad-banner"], [], []);
            Assert.Equal(2, engine.CachedPageCount);

            filters.RelieveMemoryPressure(MemoryPressureLevel.Warning);
            Assert.Same(engine, filters.EngineFilter);
            Assert.Equal(0, engine.CachedPageCount);

            var saved = Assert.Single(Directory.EnumerateFiles(Path.Combine(folder, "ContentFilter", "engine"), "*.dat"));
            var savedAt = File.GetLastWriteTimeUtc(saved);
            filters.RelieveMemoryPressure(MemoryPressureLevel.Critical);
            Assert.Null(filters.EngineFilter);
            var cosmetics = filters.Cosmetics(page, first: true, ["ad-banner"], [], []);
            Assert.Equal(".site-ad{display:none!important}\n.ad-banner{display:none!important}\n", cosmetics.Style);
            var reloaded = filters.EngineFilter;
            Assert.NotNull(reloaded);
            Assert.NotSame(engine, reloaded);
            filters.RelieveMemoryPressure(MemoryPressureLevel.Critical);
            Assert.Contains("adsOff", filters.Scriptlets(page).Page);
            reloaded = filters.EngineFilter;
            Assert.NotNull(reloaded);
            Assert.Equal(savedAt, File.GetLastWriteTimeUtc(saved));

            // With an engine on the slot, the filter stays in force there.
            nint slot = filters.SlotAddress();
            Assert.True(SlotBlocks(slot, "https://ads.example/tag.js", "https://other.example/"));
            filters.RelieveMemoryPressure(MemoryPressureLevel.Critical);
            Assert.Same(reloaded, filters.EngineFilter);
            Assert.True(SlotBlocks(slot, "https://ads.example/tag.js", "https://other.example/"));
            Assert.Contains(".ad-banner", filters.Cosmetics("https://news.example/", first: true, ["ad-banner"], [], []).Style);
        } finally {
            filters.Stop();
            Directory.Delete(folder, recursive: true);
        }
    }

    /// A device that can neither read back nor save the compiled filter, as
    /// with a damaged file or a full disk, still blocks and hides by its lists.
    [Fact]
    public void ACompiledFilterThatCannotBeKeptStillApplies() {
        const string page = "https://news.example/";
        string folder = Directory.CreateTempSubdirectory("ohm-filters-").FullName;
        var saved = Path.Combine(folder, "ContentFilter", "engine");
        FilterLibrary Launched() => new(folder, DevicePlatform.Desktop, ["en-US"], () => Chosen(), _ => { }, new TestClock(Start));
        try {
            Directory.CreateDirectory(Path.GetDirectoryName(saved)!);
            File.WriteAllText(saved, "A file where the folder of saved filters goes.");
            var filters = Launched();
            filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "news.example##.site-ad\n||ads.example^", null, null);
            CompiledEngine(filters);
            Assert.Contains(".site-ad", filters.Cosmetics(page, first: true, [], [], []).Style, StringComparison.Ordinal);
            Assert.True(SlotBlocks(filters.SlotAddress(), "https://ads.example/tag.js", page));
            filters.Stop();

            File.Delete(saved);
            filters = Launched();
            CompiledEngine(filters);
            filters.Stop();
            var file = Assert.Single(Directory.EnumerateFiles(saved, "*.dat"));
            var bytes = File.ReadAllBytes(file);
            Random.Shared.NextBytes(bytes.AsSpan(bytes.Length / 4));
            File.WriteAllBytes(file, bytes);
            filters = Launched();
            CompiledEngine(filters);
            Assert.Contains(".site-ad", filters.Cosmetics(page, first: true, [], [], []).Style, StringComparison.Ordinal);
            filters.Stop();
        } finally {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// A compile for lists switched away from before it ends neither goes in
    /// force nor replaces the saved filter the lists in force load back from.
    [Fact]
    public void ACompileForListsNoLongerWantedKeepsTheSavedFilter() {
        const string kept = "##.ad-banner\n||ads.example^";
        string large = string.Join('\n', Enumerable.Range(0, 50_000).Select(index => $"||ads{index}.example^"));
        string folder = Directory.CreateTempSubdirectory("ohm-filters-").FullName;
        string savedFolder = Path.Combine(folder, "ContentFilter", "engine");
        FilterLibrary Open() => new(folder, DevicePlatform.Desktop, ["en-US"],
            () => Chosen(),
            _ => { }, new TestClock(Start));
        try {
            var filters = Open();
            string saved;
            try {
                filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), kept, null, null);
                var engine = CompiledEngine(filters);
                saved = Assert.Single(Directory.EnumerateFiles(savedFolder, "*.dat"));
                filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), large, null, null);
                filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), kept, null, null);
                Assert.Same(engine, filters.EngineFilter);
            } finally {
                filters.Stop();
            }
            Assert.Equal(saved, Assert.Single(Directory.EnumerateFiles(savedFolder, "*.dat")));

            // The next launch's first ask loads it back and answers in full.
            var reopened = Open();
            try {
                Assert.Contains(".ad-banner{display:none!important}",
                    reopened.Cosmetics("https://news.example/", first: true, ["ad-banner"], [], []).Style);
            } finally {
                reopened.Stop();
            }
        } finally {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// A document's first ask never waits for the filter's first compile: on a
    /// device that never compiled it, the ask answers at once that the filter
    /// is pending, so the document asks again rather than keeping an empty
    /// first answer, and once compiled it answers the site's hiding and
    /// procedural rules.
    [Fact]
    public void AColdFirstAskReportsPendingUntilTheFirstCompileFinishes() {
        string folder = Directory.CreateTempSubdirectory("ohm-filters-").FullName;
        var filters = new FilterLibrary(folder, DevicePlatform.Desktop, ["en-US"],
            () => Chosen(),
            _ => { }, new TestClock(Start));
        const string page = "https://news.example/story";
        try {
            // Enough rules that the compile is still under way as the ask reads.
            string bulk = string.Join('\n', Enumerable.Range(0, 50_000).Select(index => $"||ads{index}.example^"));
            filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList),
                $"##.ad-banner\nnews.example##.site-ad\nnews.example#?#.card:has-text(Advertisement)\n{bulk}\n", null, null);
            Assert.False(Directory.Exists(Path.Combine(folder, "ContentFilter", "engine")));

            var cold = filters.Cosmetics(page, first: true, ["ad-banner"], [], []);
            Assert.Null(filters.EngineFilter);
            Assert.True(cold.Blocks);
            Assert.True(cold.Pending);
            Assert.Equal("", cold.Style);
            Assert.Empty(cold.Procedural);

            CompiledEngine(filters);
            var compiled = filters.Cosmetics(page, first: true, [], [], []);
            Assert.True(compiled.Blocks);
            Assert.False(compiled.Pending);
            Assert.Equal(".site-ad{display:none!important}\n", compiled.Style);
            Assert.Contains(compiled.Procedural, filter => filter.Contains("has-text", StringComparison.Ordinal)
                && filter.Contains("Advertisement", StringComparison.Ordinal));
        } finally {
            filters.Stop();
            Directory.Delete(folder, recursive: true);
        }
    }

    /// A page open as a new device's first lists arrive hears that its first
    /// ask is pending rather than what Ohm's own rules hide, so it asks again
    /// and gets the lists' rules for its site without loading again.
    [Fact]
    public void AFirstAskBeforeTheFirstListsArriveIsPendingUntilTheyDo() {
        var library = new Library();
        const string page = "https://news.example/story";
        CosmeticFilters Ask() => library.Filters.Cosmetics(page, first: true, [], [], []);
        Ask();
        CompiledEngine(library.Filters);
        Assert.True(Ask().Pending);

        library.Filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList), "news.example##sponsored-post", null, null);
        Assert.True(SpinWait.SpinUntil(() => !Ask().Pending, TimeSpan.FromSeconds(30)));
        Assert.Equal("sponsored-post{display:none!important}\n", Ask().Style);

        // A person who subscribes to no list waits for none.
        var alone = new Library { CustomFilters = "news.example##.own-box" };
        foreach (var list in FilterList.All) alone.Choices[list] = false;
        alone.Filters.Cosmetics(page, first: true, [], [], []);
        CompiledEngine(alone.Filters);
        Assert.Equal(".own-box{display:none!important}\n", alone.Filters.Cosmetics(page, first: true, [], [], []).Style);
    }

    /// A copy on the device other than the one the lists' state names, as an
    /// update interrupted between writing a list and its state leaves, is
    /// never converted or compiled under the key of the one named. It is
    /// discarded at once: the lists compile without it, and it is due again
    /// without validators, so a `304` can never keep it.
    [Fact]
    public void ACopyReplacedWhileReadIsNeverKeptUnderTheKeyOfTheOneBefore() {
        string folder = Directory.CreateTempSubdirectory("ohm-filters-").FullName;
        string store = Path.Combine(folder, "ContentFilter");
        var easyList = FilterLibrary.IdOf(FilterList.EasyList);
        const string text = "||ads.example^\n##.ad-banner\n";
        var announced = new BlockingCollection<ContentRuleListSet>();
        FilterLibrary Open() => new(folder, DevicePlatform.Desktop, ["en-US"],
            () => Chosen(),
            change => {
                if (change is ContentRuleListsChanged changed) announced.Add(changed.Lists);
            }, new TestClock(Start));
        bool Blocks(ContentFilter engine, string url) =>
            engine.Blocks(new ContentFilter.Request(url, "https://news.example/", ContentFilter.RequestKind.Script));
        try {
            var filters = Open();
            filters.Fetched(easyList, text, "\"v1\"", "Sat, 07 Nov 2026 12:00:00 GMT");
            filters.Stop();
            Directory.Delete(Path.Combine(store, "rules"), recursive: true);
            File.WriteAllText(Path.Combine(store, "lists", FilterList.EasyList.Name + ".txt"), "||swapped.example^\n");
            while (announced.TryTake(out _)) { }

            var reopened = Open();
            try {
                // Before anything read the copy, it is not due. The other
                // downloads report, so none holds a rebuild back.
                var before = reopened.Due();
                Assert.DoesNotContain(before, download => download.Id == easyList);
                foreach (var other in before) reopened.Failed(other.Id);

                // The rules and the filter compile from the baseline alone.
                reopened.Rules();
                Assert.True(announced.TryTake(out var rules, TimeSpan.FromSeconds(30)), "The baseline never converted.");
                Assert.NotEmpty(rules!.Identifiers);
                var engine = CompiledEngine(reopened);
                Assert.True(Blocks(engine, "https://doubleclick.net/tag.js"));
                Assert.False(Blocks(engine, "https://ads.example/tag.js"));
                Assert.False(Blocks(engine, "https://swapped.example/tag.js"));
                Assert.Equal("", reopened.Cosmetics("https://news.example/", first: true, ["ad-banner"], [], []).Style);

                // The copy is due at once, without validators, and a `304`
                // cannot keep it.
                var due = Assert.Single(reopened.Due(), download => download.Id == easyList);
                Assert.Null(due.EntityTag);
                Assert.Null(due.LastModified);
                Assert.False(reopened.NotModified(easyList));

                // A fresh copy brings the list back in full.
                Assert.True(reopened.Fetched(easyList, text, "\"v2\"", null));
                Assert.True(announced.TryTake(out _, TimeSpan.FromSeconds(30)), "The list never converted.");
                var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
                while (reopened.Cosmetics("https://other.example/", first: true, ["ad-banner"], [], []).Style.Length == 0) {
                    Assert.True(DateTime.UtcNow < deadline, "The list never compiled.");
                    Thread.Sleep(20);
                }
                Assert.True(Blocks(reopened.EngineFilter!, "https://ads.example/tag.js"));
            } finally {
                reopened.Stop();
            }
        } finally {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// The link-tracking filters memory pressure gives back are read again
    /// from their copy on the next ask, and kept from then on.
    [Fact]
    public void MemoryPressureGivesBackTheLinkTrackingFiltersWhichReadBackOnTheNextAsk() {
        var filters = new FilterLibrary(null, DevicePlatform.Desktop, ["en-US"],
            () => Chosen(cleansCopiedLinks: true),
            _ => { }, new TestClock(Start));
        Assert.Null(filters.LinkTrackingFilters());
        Assert.True(filters.Fetched(FilterLibrary.LinkTrackingId, "||news.example^$removeparam=p\n", null, null));
        var read = filters.LinkTrackingFilters();
        Assert.NotNull(read);
        Assert.Same(read, filters.LinkTrackingFilters());
        foreach (var level in new[] { MemoryPressureLevel.Warning, MemoryPressureLevel.Critical }) {
            filters.RelieveMemoryPressure(level);
            var again = filters.LinkTrackingFilters();
            Assert.NotNull(again);
            Assert.NotSame(read, again);
            Assert.Same(again, filters.LinkTrackingFilters());
            read = again;
        }
        filters.Stop();
    }

    [Fact]
    public void ReportingMemoryPressureRelievesTheFilters() {
        using var app = new OhmApp();
        var engine = CompiledEngine(app.Filters);
        app.Send(new ReportMemoryPressure(MemoryPressureLevel.Warning));
        Assert.Same(engine, app.Filters.EngineFilter);
        app.Send(new ReportMemoryPressure(MemoryPressureLevel.Critical));
        Assert.Null(app.Filters.EngineFilter);
    }

    /// Critical memory pressure racing a cold cosmetic ask never returns an
    /// empty non-pending answer that would stop first-document retries.
    [Fact]
    public async Task CriticalMemoryPressureRacingAColdCosmeticsAskNeverDropsFirstDocumentRules() {
        var library = new Library();
        library.CustomFilters = "news.example##.promo-banner";
        try {
            using var stop = new CancellationTokenSource();
            var pressure = Task.Run(() => {
                while (!stop.IsCancellationRequested) {
                    library.Filters.RelieveMemoryPressure(MemoryPressureLevel.Critical);
                    Thread.Yield();
                }
            });
            try {
                for (int i = 0; i < 60; i++) {
                    var answer = library.Filters.Cosmetics("https://news.example/", first: true, [], [], []);
                    Assert.True(answer.Pending || answer.Style.Contains(".promo-banner", StringComparison.Ordinal),
                        $"Iteration {i} returned empty non-pending cosmetics while racing critical memory pressure.");
                }
            } finally {
                stop.Cancel();
                await pressure;
            }
        } finally {
            library.Filters.Stop();
        }
    }

    /// Attaching an engine slot before its rebuild begins keeps cold cosmetic
    /// asks pending rather than answering empty and non-pending.
    [Fact]
    public async Task SlotAttachmentRacingAColdCosmeticsAskNeverDropsFirstDocumentRules() {
        var entered = new ManualResetEventSlim();
        var release = new ManualResetEventSlim();
        var library = new FilterLibrary(null, DevicePlatform.Desktop, ["en-US"],
            () => {
                entered.Set();
                release.Wait(TimeSpan.FromSeconds(10));
                return Chosen(customFilters: "news.example##.slot-banner", cleansCopiedLinks: true);
            }, _ => { }, new TestClock(Start));
        try {
            var attach = Task.Run(() => library.SlotAddress());
            Assert.True(entered.Wait(TimeSpan.FromSeconds(5)));
            var cosmetics = Task.Run(() => library.Cosmetics("https://news.example/", first: true, [], [], []));
            // Release after the cosmetic reader queues behind the slot rebuild.
            await Task.Delay(50);
            release.Set();
            await attach;
            var answer = await cosmetics;
            Assert.True(answer.Pending || answer.Style.Contains(".slot-banner", StringComparison.Ordinal));
        } finally {
            release.Set();
            library.Stop();
        }
    }

    /// Critical memory pressure clears caches but keeps an active WebKit
    /// filter in force both while a replacement compiles and across a
    /// superseded build's handoff into the next rebuild, and scriptlet reads
    /// answer immediately without blocking on the handoff.
    [Fact]
    public void CriticalMemoryPressureKeepsActiveScriptletsWhileReplacementCompiles() {
        const string resources = """
            [{"name":"set-constant.js","aliases":["set.js"],"kind":{"mime":"application/javascript"},
              "content":"ZnVuY3Rpb24gc2V0Q29uc3RhbnQoYSwgYikgeyBpZiAoc2NyaXB0bGV0V29ybGQgIT09ICdwYWdlJykgcmV0dXJuOyB3aW5kb3dbYV0gPSBiOyB9"}]
            """;
        var folder = Path.Combine(Path.GetTempPath(), $"ohm-pressure-rebuild-{Guid.NewGuid():N}");
        Directory.CreateDirectory(folder);
        var inFinally = new ManualResetEventSlim();
        var releaseFinally = new ManualResetEventSlim();
        var inHandoff = new ManualResetEventSlim();
        var releaseHandoff = new ManualResetEventSlim();
        bool handoffExited = false;
        int armedFinally = 0, armedHandoff = 0;
        var custom = "news.example##.first-rule";
        var filters = new FilterLibrary(folder, DevicePlatform.Desktop, ["en-US"],
            () => {
                if (Volatile.Read(ref armedFinally) == 1 || Volatile.Read(ref armedHandoff) == 1) {
                    string stack = Environment.StackTrace;
                    if (stack.Contains(".BuildEngine(", StringComparison.Ordinal)
                        && Interlocked.CompareExchange(ref armedFinally, 2, 1) == 1) {
                        inFinally.Set();
                        releaseFinally.Wait(TimeSpan.FromSeconds(10));
                    } else if (stack.Contains(".RebuildEngine()", StringComparison.Ordinal)
                        && !stack.Contains(".RebuildProtectedScriptlets()", StringComparison.Ordinal)
                        && Interlocked.CompareExchange(ref armedHandoff, 2, 1) == 1) {
                        inHandoff.Set();
                        releaseHandoff.Wait(TimeSpan.FromSeconds(2));
                        Volatile.Write(ref handoffExited, true);
                    }
                }
                return Chosen(customFilters: custom);
            }, _ => { }, new TestClock(Start), resourcesDigest: DigestOf(resources));
        try {
            filters.Fetched(FilterLibrary.ResourcesId, resources, null, null);
            filters.Fetched(FilterLibrary.IdOf(FilterList.EasyList),
                "news.example##+js(set, fromEasyList, true)\n", null, null);
            var active = CompiledEngine(filters);
            Assert.Contains("fromEasyList", filters.Scriptlets("https://news.example/").Page);
            Assert.True(active.CachedPageCount > 0);

            custom = "news.example##.second-rule";
            Volatile.Write(ref armedFinally, 1);
            filters.SubscriptionsChanged();
            Assert.True(inFinally.Wait(TimeSpan.FromSeconds(10)), "Replacement build never entered finally.");

            // Phase 1: critical pressure while B is compiling keeps A active.
            filters.RelieveMemoryPressure(MemoryPressureLevel.Critical);
            Assert.Equal(0, active.CachedPageCount);
            Assert.Same(active, filters.EngineFilter);
            Assert.Contains("fromEasyList", filters.Scriptlets("https://news.example/").Page);

            // Supersede B with C before releasing B's finally so B hands off
            // with `buildingEngineKey = null`, `engineRebuildWanted = false`,
            // and `engineLoading = true`.
            custom = "news.example##.third-rule";
            Volatile.Write(ref armedHandoff, 1);
            releaseFinally.Set();
            Assert.True(inHandoff.Wait(TimeSpan.FromSeconds(10)), "Superseded build never entered handoff.");

            // Phase 2: critical pressure during the handoff keeps A active,
            // and scriptlets answer immediately while the handoff is still paused.
            filters.RelieveMemoryPressure(MemoryPressureLevel.Critical);
            Assert.Equal(0, active.CachedPageCount);
            Assert.Same(active, filters.EngineFilter);
            Assert.Contains("fromEasyList", filters.Scriptlets("https://news.example/").Page);
            Assert.False(Volatile.Read(ref handoffExited),
                "Scriptlet read must answer while the replacement handoff is still paused.");

            releaseHandoff.Set();
            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(10);
            while (ReferenceEquals(filters.EngineFilter, active)
                || !filters.Cosmetics("https://news.example/", first: true, [], [], []).Style.Contains(".third-rule", StringComparison.Ordinal)) {
                Assert.True(DateTime.UtcNow < deadline, "Handoff replacement C never installed.");
                Thread.Sleep(20);
            }
        } finally {
            releaseFinally.Set();
            releaseHandoff.Set();
            filters.Stop();
            if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
        }
    }

    /// The person's own filters that only block add no hiding rule, while
    /// their hiding rules still reach the compiled lists.
    [Fact]
    public void OnlyThePersonsOwnHidingRulesReachTheCompiledLists() {
        var library = new Library();
        IEnumerable<JsonNode> Hiding(ContentRuleListSet set) =>
            set.Identifiers.SelectMany(library.Rules).Where(rule => Action(rule) == "css-display-none");

        // A blocking rule whose address spells a hiding action still blocks.
        library.CustomFilters = "||own-ads.example^\ncss-display-none$image";
        library.Filters.SubscriptionsChanged();
        var blocking = library.NextRules();
        Assert.Empty(Hiding(blocking));
        bool Blocks(string address) => blocking.Identifiers.SelectMany(library.Rules).Any(rule => Action(rule) == "block"
            && rule["trigger"]!["url-filter"]!.GetValue<string>().Contains(address, StringComparison.Ordinal));
        Assert.True(Blocks("own-ads"));
        Assert.True(Blocks("css-display-none"));

        library.CustomFilters = "||own-ads.example^\nnews.example##.own-box";
        library.Filters.SubscriptionsChanged();
        Assert.Equal(".own-box", Assert.Single(Hiding(library.NextRules()))["action"]!["selector"]!.GetValue<string>());
    }

    /// The compiled filter, once a page's ask has put it in force.
    private static ContentFilter CompiledEngine(FilterLibrary filters) {
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (true) {
            filters.Cosmetics("https://compile.example/", first: false, ["compile"], [], []);
            if (filters.EngineFilter is { } engine) return engine;
            Assert.True(DateTime.UtcNow < deadline, "The filter never compiled.");
            Thread.Sleep(20);
        }
    }

    private static string DigestOf(string text) =>
        Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(text)));

}
