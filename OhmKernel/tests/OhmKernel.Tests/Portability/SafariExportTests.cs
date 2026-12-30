using System.IO.Compression;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Actions - Safari Exports

    [Fact]
    public void SafariBookmarkHtmlKeepsTheFolderTreeAndOnlyWebLinks() {
        using var folder = new BrowserDataFolder();
        string file = folder.Write("Bookmarks.html", """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <DL><p>
                <DT><H3 FOLDED>Favorites</H3><DL>
                    <DT><H3>Books &amp; Art</H3><DL><p>
                        <DT><A ADD_DATE="1700000000" HREF="https://example.org/?a=1&amp;b=2">Jane&#39;s &lt;book&gt;</A>
                        <DT><A HREF="javascript:alert(1)">Script</A>
                        <DT><A HREF="file:///private">File</A>
                        <DT><A HREF="https://">Invalid</A>
                    </DL><p>
                </DL><p>
                <DT><H3>Reading List</H3><DL>
                    <DT><a href='http://news.example/'>News</a>
                </DL>
                <DT><A HREF="https://outside.example/">Outside</A>
            </DL>
            """);
        using var app = Importer();
        var space = Assert.Single(app.Query(new ReadSafariExport(file)).Spaces);
        Assert.Equal("Safari", space.Settings.Name);
        Assert.Equal([("Favorites", null), ("Books & Art", "Favorites"), ("Reading List", null)], FoldersOf(space));
        Assert.Equal([
            ("Jane's <book>", TabPlacement.Saved, "https://example.org/?a=1&b=2", "Books & Art"),
            ("News", TabPlacement.Saved, "http://news.example/", "Reading List"),
            ("Outside", TabPlacement.Saved, "https://outside.example/", null)
        ], TabsOf(space));
        Assert.Equal(DateTimeOffset.FromUnixTimeSeconds(1_700_000_000), space.Tabs[0].LastActivatedAt);
        Assert.Equal(ImportedAt, space.Tabs[1].LastActivatedAt);
    }

    [Theory]
    [InlineData("")]
    [InlineData("Safari Export - 2026-12-30/")]
    public void SafariExportCommitsBookmarksAndMergedHistoryInOneNewSpace(string prefix) {
        using var folder = new BrowserDataFolder();
        string path = Path.Combine(folder.Path, "Safari Export #1.zip");
        using (var archive = ZipFile.Open(path, ZipArchiveMode.Create)) {
            WriteEntry(archive, "__MACOSX/Bookmarks.html", "metadata");
            WriteEntry(archive, "__MACOSX/History.json", "metadata");
            WriteEntry(archive, prefix + "BOOKMARKS.html", """<DL><DT><A HREF="https://saved.example/">Saved</A></DL>""");
            WriteEntry(archive, prefix + "history.JSON", """
                {"metadata": {"data_type":"history"}, "history": [
                    {"url":"https://example.org/#two","title":"Newest","visits_count":4,"time_usec":1700000001000000},
                    {"url":"https://example.org/#one","title":"Earlier","time_usec":"1700000000000000"},
                    {"url":"file:///private","title":"Private","time_usec":1700000002000000}
                ]}
                """);
        }
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Mobile);
        var window = device.Showing(session);
        int before = device.Authority.Current.Spaces.Count;
        var imported = device.Query(new ReadSafariExport(new Uri(path).AbsoluteUri));
        Assert.Empty(imported.LeftOut);
        Assert.Equal(before, device.Authority.Current.Spaces.Count);
        device.Send(new ImportSpaces(device.Workspace, window, imported.Spaces));
        var space = Assert.Single(device.Authority.Current.Spaces.Skip(before));
        Assert.Equal("https://saved.example/", Assert.Single(space.Tabs).SavedUrl);
        var page = Assert.Single(space.History);
        Assert.Equal(("https://example.org/", "Newest", 5), (page.Url, page.Title, page.VisitCount));
        Assert.Equal(DateTimeOffset.FromUnixTimeSeconds(1_700_000_000), page.FirstVisitedAt);
        Assert.Equal(page.FirstVisitedAt.AddSeconds(1), page.LastVisitedAt);
    }

    [Fact]
    public void SafariRecognizesLocalizedFilesAndSkipsOtherDataBeforeItsPayload() {
        using var folder = new BrowserDataFolder();
        string path = Path.Combine(folder.Path, "Export.zip");
        using (var archive = ZipFile.Open(path, ZipArchiveMode.Create)) {
            WriteEntry(archive, "Safari/Lesezeichen.html", """<DL><A HREF="https://saved.example/">Gespeichert</A></DL>""");
            WriteEntry(archive, "Safari/Verlauf.json", """
                {"metadata":{"version":1,"data_type":"history"},"history":[
                    {"url":"https://example.org/","title":"\ud800","visits_count":0,"time_usec":1000000},
                    {"url":"https://news.example/","title":"News","visits_count":9999999999,"time_usec":2000000}
                ]}
                """);
            WriteEntry(archive, "Safari/Verlauf - Arbeit.json", """
                {"metadata":{"data_type":"history"},"history":[
                    {"url":"https://news.example/","visits_count":250000000,"time_usec":1000000}
                ]}
                """);
            WriteEntry(archive, "Safari/PaymentCards.json", """{"metadata":{"data_type":"payment_cards"},"cards":[invalid""");
            WriteEntry(archive, "Safari/History.json", """{"metadata":{"data_type":"other"},"history":[invalid""");
            WriteEntry(archive, "Safari/Passwords.csv", """<DL><A HREF="https://ignored.example/">Ignored</A></DL>""");
        }
        using var app = Importer();
        var imported = app.Query(new ReadSafariExport(path));
        Assert.Empty(imported.LeftOut);
        var space = Assert.Single(imported.Spaces);
        Assert.Equal("Gespeichert", Assert.Single(space.Tabs).Title);
        Assert.Equal([("News", BrowserDataHistoryEntry.MaximumVisitCount), ("example.org", 1)],
            space.History.Select(entry => (entry.Title, entry.VisitCount)));
    }

    [Fact]
    public void SafariSharesTheNewestHistoryLimitAcrossProfilesAndReportsTruncation() {
        using var folder = new BrowserDataFolder();
        string path = Path.Combine(folder.Path, "History.zip");
        int limit = HistoryEntryState.MaximumEntries;
        using (var archive = ZipFile.Open(path, ZipArchiveMode.Create)) {
            var visits = Enumerable.Range(1, limit).Select(index =>
                $$"""{"url":"https://example.org/{{index}}","time_usec":{{index}}000000}""");
            WriteEntry(archive, "History - Personal.json", $$"""
                {"metadata":{"data_type":"history"},"history":[{{string.Join(',', visits)}}]}
                """);
            WriteEntry(archive, "History - Work.json", """
                {"metadata":{"data_type":"history"},"history":[{"url":"https://work.example/","time_usec":1700000000000000}]}
                """);
        }
        using var app = Importer();
        var imported = app.Query(new ReadSafariExport(path));
        Assert.IsType<SessionOverLimits>(Assert.Single(imported.LeftOut).Reason);
        var history = Assert.Single(imported.Spaces).History;
        Assert.Equal(limit, history.Count);
        Assert.Equal("https://work.example/", history[0].Url);
        Assert.Equal("https://example.org/2", history[^1].Url);
    }

    [Fact]
    public void SafariKeepsReadableFilesWhenAnotherProfileIsDamaged() {
        using var folder = new BrowserDataFolder();
        string path = Path.Combine(folder.Path, "Partial.zip");
        using (var archive = ZipFile.Open(path, ZipArchiveMode.Create)) {
            WriteEntry(archive, "Bookmarks.html", "<html>No bookmarks here</html>");
            WriteEntry(archive, "History - Work.json", """{"metadata":{"data_type":"history"},"history":[broken""");
            WriteEntry(archive, "History - Home.json", """
                {"metadata":{"data_type":"history"},"history":[{"url":"https://home.example/","time_usec":1700000000000000}]}
                """);
        }
        using var app = Importer();
        var imported = app.Query(new ReadSafariExport(path));
        Assert.Equal(["Bookmarks.html", "History - Work.json"], imported.LeftOut.Select(item => item.Name));
        Assert.Equal("https://home.example/", Assert.Single(Assert.Single(imported.Spaces).History).Url);
    }

    [Fact]
    public void SafariRejectsCorruptEmptyAndOversizedExportsBeforeImport() {
        using var folder = new BrowserDataFolder();
        using var app = Importer();
        Rejection Refusal(string file) => Assert.Throws<Rejected>(() => app.Query(new ReadSafariExport(file))).Rejection;

        Assert.IsType<FileUnreadable>(Refusal(Path.Combine(folder.Path, "missing.zip")));
        Assert.IsType<BookmarksUnrecognized>(Refusal(folder.Write("bad.zip", "broken")));
        Assert.IsType<BookmarksHaveNoLinks>(Refusal(folder.Write("Bookmarks.html", "<DL></DL>")));

        string path = Path.Combine(folder.Path, "Empty.zip");
        ZipFile.Open(path, ZipArchiveMode.Create).Dispose();
        Assert.IsType<BookmarksUnrecognized>(Refusal(path));

        string crowded = Path.Combine(folder.Path, "Crowded.zip");
        using (var archive = ZipFile.Open(crowded, ZipArchiveMode.Create)) {
            for (int i = 0; i < 257; i++) archive.CreateEntry($"folder/{i}.csv");
        }
        Assert.IsType<BookmarksTooLarge>(Refusal(crowded));

        string large = Path.Combine(folder.Path, "Large.zip");
        using (var archive = ZipFile.Open(large, ZipArchiveMode.Create)) {
            var block = new byte[1024 * 1024];
            Array.Fill(block, (byte)' ');
            foreach (string profile in new[] { "Home", "Work" }) {
                using var entry = archive.CreateEntry($"History - {profile}.json", CompressionLevel.Fastest).Open();
                entry.Write("""{"metadata":{"data_type":"history"},"history":[]}"""u8);
                for (int i = 0; i < BookmarkFile.MaximumMegabytes / 2; i++) entry.Write(block);
            }
        }
        Assert.IsType<BookmarksTooLarge>(Refusal(large));
    }

    private static void WriteEntry(ZipArchive archive, string path, string text) {
        using var writer = new StreamWriter(archive.CreateEntry(path).Open());
        writer.Write(text);
    }

    #endregion
}
