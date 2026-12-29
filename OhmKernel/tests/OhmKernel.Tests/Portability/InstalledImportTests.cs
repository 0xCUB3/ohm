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

    [Theory]
    [InlineData("chrome", "Home/Library/Application Support/Google/Chrome")]
    [InlineData("brave", "Home/Library/Application Support/BraveSoftware/Brave-Browser")]
    [InlineData("edge", "Home/Library/Application Support/Microsoft Edge")]
    [InlineData("opera", "Home/Library/Application Support/com.operasoftware.Opera", true)]
    public void MacFindsAnInstalledChromiumProfileAndReadsItsBookmarksAndSession(string sourceName, string location, bool atRoot = false) {
        using var fixture = new BrowserDataFolder();
        using var app = MacImportApp(fixture);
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
    [InlineData("arc", "Home/Library/Application Support/Arc/StorableSidebar.json", "arc-rich", "StorableSidebar.json", "Arc Work")]
    [InlineData("zen", "Home/Library/Application Support/zen/Profiles/fixture/zen-sessions.jsonlz4",
        "zen-rich", "profile/zen-sessions.jsonlz4", "Zen Work")]
    [InlineData("firefox", "Home/Library/Application Support/Firefox/Profiles/fixture/sessionstore.jsonlz4",
        "firefox-lz4", "profile/sessionstore.jsonlz4", "fixture")]
    public void MacUsesTheSharedSessionReaderForAnInstalledProfile(string sourceName, string location, string fixtureName,
        string document, string spaceName) {
        using var fixture = new BrowserDataFolder();
        using var app = MacImportApp(fixture);
        var source = ImportSource.Named(sourceName)!;
        fixture.Copy(ImportFixture(fixtureName, document), location);
        Assert.Equal([source], app.Query(new InstalledImportSources()));
        var offered = Assert.Single(app.Query(new InstalledImportProfiles(source)));
        Assert.Contains(app.Query(new ReadInstalledImport(source, offered.Id)).Spaces,
            space => space.Settings.Name == spaceName && space.Tabs.Count > 0);
    }

    [Fact]
    public void MacFindsSafariAndReadsItsBookmarksAndSession() {
        using var fixture = new BrowserDataFolder();
        using var app = MacImportApp(fixture);
        fixture.Copy(ImportFixture("safari-profile", "Bookmarks.plist"), "Home/Library/Safari/Bookmarks.plist");
        fixture.Copy(ImportFixture("safari-profile", "LastSession.plist"), "Home/Library/Safari/LastSession.plist");

        Assert.Equal([ImportSource.Safari], app.Query(new InstalledImportSources()));
        var offered = Assert.Single(app.Query(new InstalledImportProfiles(ImportSource.Safari)));
        var space = Assert.Single(app.Query(new ReadInstalledImport(ImportSource.Safari, offered.Id)).Spaces);
        Assert.Contains(space.Tabs, tab => tab.SavedAddress == "https://developer.apple.com/safari/" && tab.Placement == TabPlacement.Saved);
        Assert.Contains(space.Tabs, tab => tab.Url == "https://open.safari.example/" && tab.Placement == TabPlacement.Current);
    }

    [Fact]
    public void MacHandlesUnreadableSafariDataWithoutCrashing() {
        if (OperatingSystem.IsWindows() || Environment.IsPrivilegedProcess) return;
        using var fixture = new BrowserDataFolder();
        using var app = MacImportApp(fixture);
        string safari = Path.Combine(fixture.Path, "Home", "Library", "Safari");
        string bookmarks = fixture.Copy(ImportFixture("safari-profile", "Bookmarks.plist"), "Home/Library/Safari/Bookmarks.plist");
        var originalFileMode = File.GetUnixFileMode(bookmarks);
        var originalDirMode = File.GetUnixFileMode(safari);
        try {
            File.SetUnixFileMode(bookmarks, UnixFileMode.None);
            Assert.Equal([ImportSource.Safari], app.Query(new InstalledImportSources()));
            var offered = Assert.Single(app.Query(new InstalledImportProfiles(ImportSource.Safari)));
            Assert.IsType<FileUnreadable>(Assert.Throws<Rejected>(() =>
                app.Query(new ReadInstalledImport(ImportSource.Safari, offered.Id))).Rejection);

            fixture.Copy(ImportFixture("safari-profile", "LastSession.plist"), "Home/Library/Safari/LastSession.plist");
            var read = app.Query(new ReadInstalledImport(ImportSource.Safari, offered.Id));
            Assert.Contains(read.LeftOut, item => item.Name == ImportSource.Safari.Title && item.Reason is FileUnreadable);
            Assert.Contains(Assert.Single(read.Spaces).Tabs, tab => tab.Url == "https://open.safari.example/");

            File.SetUnixFileMode(safari, UnixFileMode.None);
            Assert.Equal([ImportSource.Safari], app.Query(new InstalledImportSources()));
            Assert.Empty(app.Query(new InstalledImportProfiles(ImportSource.Safari)));
        } finally {
            File.SetUnixFileMode(safari, originalDirMode);
            File.SetUnixFileMode(bookmarks, originalFileMode);
        }
    }

    [Fact]
    public void MacInstalledImportIgnoresProfileMetadataThatNamesPathsOutsideTheBrowserFolder() {
        using var fixture = new BrowserDataFolder();
        using var app = MacImportApp(fixture);
        fixture.Write("Home/Library/Application Support/Google/Chrome/Local State",
            """{"profile":{"info_cache":{"..":{"name":"Outside"},"../../../Other":{"name":"Elsewhere"}}}}""");
        fixture.Write("Home/Library/Application Support/Google/Bookmarks", Bar("outside"));
        fixture.Write("Home/Library/Other/Bookmarks", Bar("elsewhere"));
        Assert.Equal([ImportSource.Chrome], app.Query(new InstalledImportSources()));
        Assert.Empty(app.Query(new InstalledImportProfiles(ImportSource.Chrome)));
        Assert.IsType<FileUnreadable>(Assert.Throws<Rejected>(() =>
            app.Query(new ReadInstalledImport(ImportSource.Chrome, "mac:0:Home:.."))).Rejection);
    }

    private static OhmApp MacImportApp(BrowserDataFolder fixture) =>
        new(new AppConfiguration(null, DevicePlatform.Desktop), new TestClock(DateTimeOffset.UnixEpoch), new TestIds(),
            new InstalledImportFolders(local: null, roaming: null, home: Path.Combine(fixture.Path, "Home")));

    #endregion
}
