using System.Text.Json.Nodes;

using OhmKernel.Application;

using Xunit;

using static OhmKernel.Application.ContentFilter;

namespace OhmKernel.Tests;

/// What the compiled filter lists decide for a page's requests, which every
/// engine enforces and nothing on screen reveals when it is wrong.
public sealed class ContentFilterTests {
    private const string Page = "https://news.example/story";

    private static ContentFilterSlot SlotWith(params string[] lists) {
        var slot = new ContentFilterSlot();
        using var filter = Compile(lists);
        slot.Install(filter);
        return slot;
    }

    private static Request Image(string url, string page = Page) => new(url, page, RequestKind.Image);

    [Fact]
    public void ExceptionsImportantAndBadfiltersDecideTogetherAcrossLists() {
        using var slot = SlotWith(
            "||ads.example^\n||track.example^$important\n||pixel.example^\n||widgets.example^",
            "@@||ads.example/allowed^\n@@||track.example^\n||pixel.example^$badfilter");

        Assert.True(slot.Blocks(Image("https://ads.example/banner.png")));
        Assert.False(slot.Blocks(Image("https://ads.example/allowed/banner.png")));
        Assert.True(slot.Blocks(Image("https://track.example/p.gif")));
        Assert.False(slot.Blocks(Image("https://pixel.example/p.gif")));
        Assert.True(slot.Blocks(Image("https://cdn.widgets.example/w.png")));
    }

    [Fact]
    public void PartyDomainAndTypeOptionsScopeAFilter() {
        using var slot = SlotWith("||cdn.example^$third-party,script\n||social.example^$domain=news.example");

        Assert.True(slot.Blocks(new Request("https://cdn.example/lib.js", Page, RequestKind.Script)));
        Assert.False(slot.Blocks(new Request("https://cdn.example/lib.js", "https://cdn.example/", RequestKind.Script)));
        Assert.False(slot.Blocks(Image("https://cdn.example/logo.png")));
        Assert.True(slot.Blocks(Image("https://social.example/like.png")));
        Assert.False(slot.Blocks(Image("https://social.example/like.png", "https://blog.example/")));
    }

    [Fact]
    public void AFilterThatWouldServeAReplacementAllowsTheRequest() {
        using var slot = SlotWith("||tags.example/gtm.js$script,redirect=googletagmanager_gtm.js\n||tags.example/pixel.gif");

        Assert.False(slot.Blocks(new Request("https://tags.example/gtm.js", Page, RequestKind.Script)));
        Assert.True(slot.Blocks(Image("https://tags.example/pixel.gif")));
    }

    [Fact]
    public void ASlotKeepsItsFilterAndSwapsWhole() {
        using var slot = new ContentFilterSlot();
        Assert.False(slot.Blocks(Image("https://ads.example/banner.png")));

        using (var first = Compile(["||ads.example^"])) slot.Install(first);
        Assert.True(slot.Blocks(Image("https://ads.example/banner.png")));

        using (var second = Compile(["||track.example^"])) slot.Install(second);
        Assert.False(slot.Blocks(Image("https://ads.example/banner.png")));
        Assert.True(slot.Blocks(Image("https://track.example/p.gif")));

        slot.Install(null);
        Assert.False(slot.Blocks(Image("https://track.example/p.gif")));
    }

    [Fact]
    public void ASavedFilterLoadsWithTheSameDecisionsAndDamageIsRefused() {
        string folder = Directory.CreateTempSubdirectory("ohm-filters-").FullName, path = Path.Combine(folder, "saved.dat");
        byte[] saved;
        using (var filter = Compile(["||track.example^\n@@||track.example/ok^"])) saved = filter.Save();
        File.WriteAllBytes(path, saved);

        using (var loaded = Load(path)) {
            Assert.NotNull(loaded);
            // The next filter takes the file's place while this one reads it.
            File.Delete(path);
            using var slot = new ContentFilterSlot();
            slot.Install(loaded);
            Assert.True(slot.Blocks(Image("https://track.example/p.gif")));
            Assert.False(slot.Blocks(Image("https://track.example/ok/p.gif")));
        }

        var damaged = saved.ToArray();
        damaged[^1] ^= 0xFF;
        File.WriteAllBytes(path, damaged);
        Assert.Null(Load(path));
        File.WriteAllBytes(path, []);
        Assert.Null(Load(path));
        Directory.Delete(folder, recursive: true);
    }

    [Fact]
    public void ContentRulesKeepExceptionsApartFromTheRulesTheyUndo() {
        static string Action(ReadOnlySpan<byte> rule) => JsonNode.Parse(rule)!["action"]!["type"]!.GetValue<string>();
        var actions = WithContentRules(["||track.example^\nnews.example##.sponsored", "@@||track.example/ok^"], (json, rules) => {
            var blocking = new List<string>();
            var exceptions = new List<string>();
            foreach (var range in rules.Rules) blocking.Add(Action(json[range]));
            foreach (var range in rules.Exceptions) exceptions.Add(Action(json[range]));
            return (blocking, exceptions);
        });

        Assert.Contains("block", actions.blocking);
        Assert.Contains("css-display-none", actions.blocking);
        Assert.NotEmpty(actions.exceptions);
        Assert.All(actions.exceptions, action => Assert.Equal("ignore-previous-rules", action));
        Assert.DoesNotContain("ignore-previous-rules", actions.blocking);
    }

    [Fact]
    public void APagesResourcesAreAskedForOnceAndTheLeastRecentGoFirst() {
        using var filter = Compile(["news.example##.site-ad\n##.ad-banner"]);
        string PageAt(int index) => $"https://site{index}.example/";

        var first = filter.ResourcesFor(Page);
        Assert.Same(first, filter.ResourcesFor(Page));
        Assert.Equal(1, filter.NativeResourceLookups);
        Assert.Equal([".site-ad"], first.HideSelectors);

        // 128 pages are kept; asking about one keeps it, and the one asked
        // about least recently goes first.
        for (int index = 0; index < 127; index++) filter.ResourcesFor(PageAt(index));
        Assert.Equal(128, filter.CachedPageCount);
        filter.ResourcesFor(Page);
        filter.ResourcesFor(PageAt(127));
        Assert.Equal(128, filter.CachedPageCount);
        Assert.Equal(129, filter.NativeResourceLookups);
        filter.ResourcesFor(Page);
        Assert.Equal(129, filter.NativeResourceLookups);
        filter.ResourcesFor(PageAt(0));
        Assert.Equal(130, filter.NativeResourceLookups);

        filter.ClearCaches();
        Assert.Equal(0, filter.CachedPageCount);
        Assert.Equal(first.HideSelectors, filter.ResourcesFor(Page).HideSelectors);
        Assert.Equal(131, filter.NativeResourceLookups);
    }

    [Fact]
    public void ConcurrentPagesShareOneFilterAndKeepAtMostTheBound() {
        using var filter = Compile(["##.ad-banner"]);
        Parallel.For(0, 1_000, index => Assert.Empty(filter.ResourcesFor($"https://site{index % 300}.example/").HideSelectors));
        Assert.Equal(128, filter.CachedPageCount);
    }

    [Fact]
    public void APageDescribesItsSiteRulesAndTheGenericRulesForWhatItShows() {
        using var filter = Compile(["""
            ##.ad-banner
            ###sponsor
            ##.café-ad
            news.example##.site-ad
            news.example#@#.ad-banner
            news.example#?#.card:has-text(Advertisement)
            @@||quiet.example^$generichide
            """]);

        var news = filter.ResourcesFor(Page);
        Assert.Equal([".site-ad"], news.HideSelectors);
        Assert.Contains(".ad-banner", news.Exceptions);
        Assert.False(news.GenericHide);
        Assert.Contains(news.ProceduralActions, action => action.Contains("Advertisement", StringComparison.Ordinal));
        Assert.Equal("", news.InjectedScript);
        Assert.True(filter.ResourcesFor("https://quiet.example/").GenericHide);

        // The query and its answer cross as UTF-8 JSON, escapes included.
        Assert.Equal(new[] { "#sponsor", ".ad-banner", ".café-ad" },
            filter.HiddenSelectors(["ad-banner", "article", "café-ad"], ["sponsor"], []).Order(StringComparer.Ordinal));
        Assert.Equal(["#sponsor"], filter.HiddenSelectors(["ad-banner"], ["sponsor"], [.. news.Exceptions, "[data-ad=\"top\"]"]));
        Assert.Empty(filter.HiddenSelectors([], [], []));
    }

    [Fact]
    public void ExplainNamesTheMatchingFilterAndException() {
        var blocked = Explain(
            chosen: ["||track.example^$script\n@@||track.example/ok.js^$script"],
            added: [],
            resources: null,
            request: new Request("https://track.example/bad.js", Page, RequestKind.Script));
        Assert.Equal("block", blocked.Verdict);
        Assert.True(blocked.Matched);
        Assert.Equal("||track.example^$script", blocked.Filter);
        Assert.Null(blocked.Exception);

        var allowed = Explain(
            chosen: ["||track.example^$script\n@@||track.example/ok.js^$script"],
            added: [],
            resources: null,
            request: new Request("https://track.example/ok.js", Page, RequestKind.Script));
        Assert.Equal("allow", allowed.Verdict);
        Assert.False(allowed.Matched);
        Assert.Equal("@@||track.example/ok.js^$script", allowed.Exception);
    }
}
