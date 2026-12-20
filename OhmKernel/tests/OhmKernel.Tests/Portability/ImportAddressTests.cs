using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// The addresses an import keeps, read as the Apple platforms read them, so a
/// browser-data file either side writes reads back the same on both.
public sealed partial class BrowserContractsTests {
    [Theory]
    // Only http and https addresses with a host are kept.
    [InlineData("ftp://example.com/", null)]
    [InlineData("javascript:alert(1)", null)]
    [InlineData("example.com", null)]
    [InlineData("https:example.com", null)]
    [InlineData("https://", null)]
    [InlineData(" https://example.com", null)]
    // The scheme is lowercased, credentials go, and the rest keeps its case.
    [InlineData("HTTPS://Example.COM/Path", "https://Example.COM/Path")]
    [InlineData("http://user:pass@example.com/a?b=c#d", "http://example.com/a?b=c#d")]
    [InlineData("https://a@b@c.com/", "https://c.com/")]
    [InlineData("https://example.com?x", "https://example.com?x")]
    // What a component cannot hold, and a `%` that starts no escape, is
    // escaped where it stands; the escapes it spells are kept.
    [InlineData("https://example.com/a b", "https://example.com/a%20b")]
    [InlineData("https://example.com/ä", "https://example.com/%C3%A4")]
    [InlineData("https://example.com/😀", "https://example.com/%F0%9F%98%80")]
    [InlineData("https://example.com/a|b", "https://example.com/a%7Cb")]
    [InlineData("https://example.com/%41", "https://example.com/%41")]
    [InlineData("https://example.com/%zz", "https://example.com/%25zz")]
    [InlineData("https://example.com/a%%41", "https://example.com/a%25%41")]
    [InlineData("https://example.com/?a=%zz&b=ü", "https://example.com/?a=%25zz&b=%C3%BC")]
    [InlineData("https://example.com/#frag ment", "https://example.com/#frag%20ment")]
    [InlineData("https://example.com/search.php?s={%22com%22:{%22resultType%22:[1]}}",
        "https://example.com/search.php?s=%7B%22com%22:%7B%22resultType%22:%5B1%5D%7D%7D")]
    // A host has its escapes undone and is written in its IDNA form; one
    // holding what a host cannot hold is no address.
    [InlineData("https://bücher.de/", "https://xn--bcher-kva.de/")]
    [InlineData("https://BÜCHER.de/x", "https://xn--bcher-kva.de/x")]
    [InlineData("https://例子.测试/", "https://xn--fsqu00a.xn--0zwm56d/")]
    [InlineData("https://ex%41mple.com/", "https://exAmple.com/")]
    [InlineData("https://xn--.com/", null)]
    [InlineData("https://ex ample.com/", null)]
    [InlineData("https://ex<ample.com/", null)]
    [InlineData("https://ex%zzample.com/", null)]
    // A port loses its leading zeros and an empty one is dropped; an IP
    // literal ends its host.
    [InlineData("https://example.com:08080/x", "https://example.com:8080/x")]
    [InlineData("https://example.com:/", "https://example.com/")]
    [InlineData("https://example.com:abc/", null)]
    [InlineData("https://[::1]:8080/a", "https://[::1]:8080/a")]
    [InlineData("https://[::1]x/", null)]
    [InlineData("https://[::1", null)]
    public void AnImportKeepsAnAddressAsTheApplePlatformsReadIt(string source, string? kept) {
        Assert.Equal(kept, ImportAddress.Read(source)?.Spelling);
        // What an import keeps is what a browser-data file may hold.
        if (kept is not null) Assert.True(ImportAddress.TryReadStored(kept, removesFragment: false, out _));
    }

    [Fact]
    public void AnImportKeepsLongAddressesUpToOhmsMaximumAndRejectsLongerOnes() {
        const string prefix = "https://example.com/";
        var overOldLimit = prefix + new string('a', 8_193 - prefix.Length);
        var atMaximum = prefix + new string('a', AddressResolution.MaximumUrlLength - prefix.Length);
        var overMaximum = prefix + new string('a', AddressResolution.MaximumUrlLength + 1 - prefix.Length);
        var now = DateTimeOffset.UtcNow;

        foreach (var valid in new[] { overOldLimit, atMaximum }) {
            Assert.Equal(valid, ImportAddress.Read(valid)?.Spelling);
            Assert.True(ImportAddress.TryReadStored(valid, removesFragment: false, out var stored));
            Assert.Equal(valid, stored?.Spelling);

            var history = BrowserDataHistoryEntry.From(new HistoryEntryState(Guid.NewGuid(), valid, "Long", now, now, 1));
            var materializedHistory = Assert.Single(BrowserDataHistoryEntry.Materialize([history], maximum: 10, Guid.NewGuid));
            Assert.Equal(valid, materializedHistory.Url);

            var tab = BrowserDataTab.From(new TabState(Guid.NewGuid(), "Long", valid, NativeContent: null, SavedUrl: valid,
                "globe", FaviconUrl: null, IconAccent: null, StoredIconMode: null, TabPlacement.Saved, FolderId: null,
                SplitGroupId: null, now, PositionModifiedAt: null, CustomTitle: null, TitleModifiedAt: null,
                KeepsPageLoaded: false));
            var materializedTab = tab.Materialize(Guid.NewGuid(), new Dictionary<Guid, Guid>(), new Dictionary<Guid, Guid>());
            Assert.Equal(valid, materializedTab.Url);
            Assert.Equal(valid, materializedTab.SavedUrl);
        }

        Assert.Null(ImportAddress.Read(overMaximum));
        Assert.False(ImportAddress.TryReadStored(overMaximum, removesFragment: false, out _));
        var invalidHistory = new BrowserDataHistoryEntry(overMaximum, "Too long", now, now, 1);
        Assert.IsType<ArchiveInvalid>(Assert.Throws<Rejected>(() =>
            BrowserDataHistoryEntry.Materialize([invalidHistory], maximum: 10, Guid.NewGuid)).Rejection);
        var invalidTab = new BrowserDataTab(Guid.NewGuid(), "Too long", NativeContent: null, overMaximum, overMaximum,
            "globe", TabPlacement.Saved, FolderId: null, SplitGroupId: null, now);
        Assert.IsType<ArchiveInvalid>(Assert.Throws<Rejected>(() =>
            invalidTab.Materialize(Guid.NewGuid(), new Dictionary<Guid, Guid>(), new Dictionary<Guid, Guid>())).Rejection);
    }

    [Theory]
    [InlineData('é', 6)]
    [InlineData(' ', 3)]
    public void AnImportEnforcesTheMaximumLengthAfterPercentEscaping(char expanded, int escapedLength) {
        const string prefix = "https://example.com/";
        int budget = AddressResolution.MaximumUrlLength - prefix.Length;
        int atMaxCount = budget / escapedLength;
        int filler = budget - (atMaxCount * escapedLength);
        string rawAtMax = prefix + new string(expanded, atMaxCount) + new string('a', filler);
        string rawOverMax = prefix + new string(expanded, atMaxCount + 1);
        var now = DateTimeOffset.UtcNow;

        Assert.True(rawAtMax.Length <= AddressResolution.MaximumUrlLength);
        Assert.True(rawOverMax.Length <= AddressResolution.MaximumUrlLength);

        var accepted = ImportAddress.Read(rawAtMax);
        Assert.NotNull(accepted);
        Assert.Equal(AddressResolution.MaximumUrlLength, accepted.Value.Spelling.Length);
        Assert.True(ImportAddress.TryReadStored(accepted.Value.Spelling, removesFragment: false, out var stored));
        Assert.Equal(accepted.Value.Spelling, stored?.Spelling);

        var history = BrowserDataHistoryEntry.From(new HistoryEntryState(Guid.NewGuid(), rawAtMax, "Escaped", now, now, 1));
        var materializedHistory = Assert.Single(BrowserDataHistoryEntry.Materialize([history], maximum: 10, Guid.NewGuid));
        Assert.Equal(accepted.Value.Spelling, materializedHistory.Url);

        var tab = BrowserDataTab.From(new TabState(Guid.NewGuid(), "Escaped", rawAtMax, NativeContent: null, SavedUrl: rawAtMax,
            "globe", FaviconUrl: null, IconAccent: null, StoredIconMode: null, TabPlacement.Saved, FolderId: null,
            SplitGroupId: null, now, PositionModifiedAt: null, CustomTitle: null, TitleModifiedAt: null,
            KeepsPageLoaded: false));
        var materializedTab = tab.Materialize(Guid.NewGuid(), new Dictionary<Guid, Guid>(), new Dictionary<Guid, Guid>());
        Assert.Equal(accepted.Value.Spelling, materializedTab.Url);
        Assert.Equal(accepted.Value.Spelling, materializedTab.SavedUrl);

        Assert.Null(ImportAddress.Read(rawOverMax));
        Assert.False(ImportAddress.TryReadStored(rawOverMax, removesFragment: false, out _));
    }
}
