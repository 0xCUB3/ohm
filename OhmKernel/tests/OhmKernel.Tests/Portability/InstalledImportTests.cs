using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Actions - Installed Imports

    [Theory]
    [InlineData("chrome", "Local/Google/Chrome/User Data")]
    [InlineData("chromeBeta", "Local/Google/Chrome Beta/User Data")]
    [InlineData("chromeDev", "Local/Google/Chrome Dev/User Data")]
    [InlineData("chromeCanary", "Local/Google/Chrome SxS/User Data")]
    [InlineData("chromium", "Local/Chromium/User Data")]
    [InlineData("brave", "Local/BraveSoftware/Brave-Browser/User Data")]
    [InlineData("edge", "Local/Microsoft/Edge/User Data")]
    [InlineData("vivaldi", "Local/Vivaldi/User Data")]
    [InlineData("opera", "Roaming/Opera Software/Opera Stable", true)]
    [InlineData("dia", "Local/Dia/User Data")]
    [InlineData("dia", "Local/Packages/TheBrowserCompany.Dia_fixture/LocalCache/Local/Dia/User Data")]
    [InlineData("comet", "Local/Perplexity/Comet/User Data")]
    [InlineData("comet", "Local/Comet/User Data")]
    [InlineData("aside", "Local/Aside/User Data")]
    [InlineData("egoLite", "Local/Citro Labs/ego lite/User Data")]
    public void WindowsFindsAnInstalledProfileAndReadsItsBookmarksAndSession(string sourceName, string location, bool atRoot = false) {
        using var fixture = new BrowserDataFolder();
        using var app = WindowsImportApp(fixture);
        var source = ImportSource.Named(sourceName)!;
        Directory.CreateDirectory(Path.Combine(fixture.Path, location));
        Assert.Equal([source], app.Query(new InstalledImportSources()));
        Assert.Empty(app.Query(new InstalledImportProfiles(source)));

        string profile = atRoot ? location : location + "/Default";
        fixture.Write(profile + "/Preferences", "{}");
        fixture.Write(profile + "/Bookmarks", Bar("saved"));
        fixture.Copy(ImportFixture("chromium-windows", "Sessions/Session_1"), profile + "/Sessions/Session_1");
        var offered = Assert.Single(app.Query(new InstalledImportProfiles(source)));
        var space = Assert.Single(app.Query(new ReadInstalledImport(source, offered.Id)).Spaces);
        Assert.Contains(space.Tabs, tab => tab.SavedAddress == "https://saved.example/" && tab.Placement == TabPlacement.Saved);
        Assert.Contains(space.Tabs, tab => tab.Placement == TabPlacement.Current);
    }

    [Theory]
    [InlineData("arc", "Local/Packages/TheBrowserCompany.Arc_fixture/LocalCache/Local/Arc/StorableSidebar.json",
        "arc-rich", "StorableSidebar.json", "Arc Work")]
    [InlineData("arc", "Local/Arc/StorableSidebar.json", "arc-rich", "StorableSidebar.json", "Arc Work")]
    [InlineData("zen", "Roaming/zen/Profiles/fixture/zen-sessions.jsonlz4", "zen-rich", "profile/zen-sessions.jsonlz4", "Zen Work")]
    [InlineData("firefox", "Roaming/Mozilla/Firefox/Profiles/fixture/sessionstore.jsonlz4",
        "firefox-lz4", "profile/sessionstore.jsonlz4", "fixture")]
    [InlineData("firefox", "Local/Packages/Mozilla.Firefox_fixture/LocalCache/Roaming/Mozilla/Firefox/Profiles/fixture/sessionstore-backups/recovery.jsonlz4",
        "firefox-lz4", "profile/sessionstore.jsonlz4", "fixture")]
    public void WindowsUsesTheSharedSessionReaderForAnInstalledProfile(string sourceName, string location, string fixtureName,
        string document, string spaceName) {
        using var fixture = new BrowserDataFolder();
        using var app = WindowsImportApp(fixture);
        var source = ImportSource.Named(sourceName)!;
        fixture.Copy(ImportFixture(fixtureName, document), location);
        Assert.Equal([source], app.Query(new InstalledImportSources()));
        var offered = Assert.Single(app.Query(new InstalledImportProfiles(source)));
        Assert.Contains(app.Query(new ReadInstalledImport(source, offered.Id)).Spaces,
            space => space.Settings.Name == spaceName && space.Tabs.Count > 0);
    }

    [Fact]
    public void InstalledImportIgnoresProfileMetadataThatNamesPathsOutsideTheBrowserFolder() {
        using var fixture = new BrowserDataFolder();
        using var app = WindowsImportApp(fixture);
        fixture.Write("Local/Google/Chrome/User Data/Local State",
            """{"profile":{"info_cache":{"..":{"name":"Outside"},"..\\..\\..\\Other":{"name":"Elsewhere"}}}}""");
        fixture.Write("Local/Google/Chrome/Bookmarks", Bar("outside"));
        fixture.Write("Local/Other/Bookmarks", Bar("elsewhere"));
        Assert.Equal([ImportSource.Chrome], app.Query(new InstalledImportSources()));
        Assert.Empty(app.Query(new InstalledImportProfiles(ImportSource.Chrome)));
        Assert.IsType<FileUnreadable>(Assert.Throws<Rejected>(() =>
            app.Query(new ReadInstalledImport(ImportSource.Chrome, "0:Local:.."))).Rejection);
    }

    private static OhmApp WindowsImportApp(BrowserDataFolder fixture) =>
        new(new AppConfiguration(null, DevicePlatform.Windows), new TestClock(DateTimeOffset.UnixEpoch), new TestIds(),
            new InstalledImportFolders(Path.Combine(fixture.Path, "Local"), Path.Combine(fixture.Path, "Roaming")));

    #endregion
}
