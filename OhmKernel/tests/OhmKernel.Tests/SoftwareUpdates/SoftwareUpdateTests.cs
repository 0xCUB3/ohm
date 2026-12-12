using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Checks the update trust decisions the core answers an installed updater:
/// which channel it follows, which release it offers, and whether a release
/// is newer than the running build. These only ever refuse; the updater
/// still verifies the downloaded file itself.
public sealed class SoftwareUpdateTests {
    #region Static Variables

    private static readonly StandaloneAnswers Answers = new();

    #endregion

    #region Actions - Newer

    private static bool IsNewer(long runningBuild, string? runningVersion, long offeredBuild, string? offeredVersion,
        DevicePlatform? platform = null) =>
        Answers.Query(new UpdateIsNewer(platform ?? DevicePlatform.Windows, runningBuild, runningVersion, offeredBuild,
            offeredVersion));

    /// An equal or older build is never newer, whatever version it shows.
    [Theory]
    [InlineData(1090, "0.11.90", 1090, "0.11.90")]
    [InlineData(1090, "0.11.90", 1090, "0.11.95")]
    [InlineData(1090, "0.11.90", 1089, "0.11.95")]
    [InlineData(1090, "0.11.90", 0, null)]
    public void RefusesAnEqualOrOlderBuild(long runningBuild, string runningVersion, long offeredBuild, string? offeredVersion) =>
        Assert.False(IsNewer(runningBuild, runningVersion, offeredBuild, offeredVersion));

    /// A legitimate update has a greater build and a later version.
    [Fact]
    public void OffersALegitimateUpdate() {
        Assert.True(IsNewer(1090, "0.11.90", 1095, "0.11.95"));
        Assert.True(IsNewer(1090, "1.9", 1091, "1.10"));
        Assert.True(IsNewer(1090, "2.0", 1091, "2.0.1"));
    }

    /// A greater build that shows an older or equal version is refused where
    /// the platform refuses older shown versions, as the Mac's updater does,
    /// and goes by its build alone where it does not.
    [Fact]
    public void RefusesANewerBuildShowingAnOlderVersion() {
        Assert.False(IsNewer(100, "2.0", 101, "1.9"));
        Assert.False(IsNewer(100, " 2.0 ", 101, "2.0"));
        Assert.False(IsNewer(100, "2.0", 101, "2.00"));
        Assert.False(IsNewer(100, "2.0", 101, "1.9", DevicePlatform.Desktop));
        Assert.True(IsNewer(100, "2.0", 101, "1.9", DevicePlatform.Mobile));
    }

    /// A missing or blank version on either side refuses nothing by itself:
    /// the build decides, as on the Mac.
    [Theory]
    [InlineData(null, null)]
    [InlineData("0.11.90", null)]
    [InlineData("0.11.90", "")]
    [InlineData("0.11.90", " \n\t")]
    [InlineData(null, "0.11.80")]
    [InlineData("", "0.11.80")]
    public void LetsTheBuildDecideWithoutAShownVersion(string? runningVersion, string? offeredVersion) {
        Assert.True(IsNewer(1090, runningVersion, 1095, offeredVersion));
        Assert.False(IsNewer(1090, runningVersion, 1090, offeredVersion));
    }

    /// A shown version outside the grammar is refused, whatever its build,
    /// rather than letting the build decide: a sign, a suffix or prefix, a
    /// space or an invisible character inside, an empty number, a digit of
    /// another script, or a number too long to be a release's.
    [Theory]
    [InlineData("+0.11.95")]
    [InlineData("-0.11.95")]
    [InlineData("0.11.95-beta")]
    [InlineData("0.11.95 beta")]
    [InlineData("v0.11.95")]
    [InlineData("0.11. 95")]
    [InlineData("0..11.95")]
    [InlineData("0.11.95.")]
    [InlineData(".0.11.95")]
    [InlineData("\u0660.\u0661\u0661.\u0669\u0665")]
    [InlineData("\uFF10.\uFF11\uFF11.\uFF19\uFF15")]
    [InlineData("0.11.95\u200B")]
    [InlineData("\u200F0.11.95")]
    [InlineData("0.11.9\u20605")]
    [InlineData("0.11\u202895")]
    public void RefusesAShownVersionOutsideTheGrammar(string offeredVersion) {
        Assert.False(IsNewer(1090, "0.11.90", 1095, offeredVersion));
        Assert.False(IsNewer(1090, "0.11.90", 1095, offeredVersion, DevicePlatform.Desktop));
        Assert.True(IsNewer(1090, "0.11.90", 1095, offeredVersion, DevicePlatform.Mobile));
    }

    /// White space around a version, a line separator among it, is not part
    /// of it; a version the packaging wrote outside the grammar refuses every
    /// shown version, since nothing can be ordered against it.
    [Fact]
    public void ReadsAroundWhiteSpaceAndRefusesAgainstAnUnreadableRunningVersion() {
        Assert.True(IsNewer(1090, "0.11.90", 1095, "  0.11.95\n"));
        Assert.True(IsNewer(1090, "0.11.90", 1095, "0.11.95\u2028"));
        Assert.False(IsNewer(1090, "0.11.90-dev", 1095, "0.11.95"));
    }

    /// Numbers too large for any integer still order by their digits up to
    /// the grammar's 64 characters, past which a version is refused; builds
    /// at the edge of the range order exactly, and a negative build is never a release.
    [Fact]
    public void OrdersHugeNumbersWithoutOverflow() {
        Assert.True(IsNewer(1, "1.99999999999999999999", 2, "1.100000000000000000000"));
        Assert.False(IsNewer(1, "1.100000000000000000000", 2, "1.99999999999999999999"));
        Assert.False(IsNewer(1, "99999999999999999999999.1", 2, "99999999999999999999999.01"));
        Assert.True(IsNewer(long.MaxValue - 1, null, long.MaxValue, null));
        Assert.False(IsNewer(long.MaxValue, null, long.MaxValue, null));
        Assert.False(IsNewer(long.MaxValue, null, long.MinValue, null));
        Assert.False(IsNewer(-5, null, -1, null));
        Assert.True(IsNewer(1090, "0.11.90", 1095, "1." + new string('0', 62)));
        Assert.False(IsNewer(1090, "0.11.90", 1095, "1." + new string('0', 63)));
        Assert.False(IsNewer(1090, "0.11.90", 1095, "0.11." + new string('9', 70)));
        Assert.False(IsNewer(1090, "0.11.90", 1095, string.Join('.', Enumerable.Repeat("9", 40))));
    }

    #endregion

    #region Actions - Choosing

    private static int? Choose(UpdateChannel channel, params UpdateCandidate[] candidates) =>
        Answers.Query(new ChooseUpdateCandidate(DevicePlatform.Windows, channel, 1090, "0.11.90", candidates)).Index;

    /// The greatest newer build of the channel is offered, the first where
    /// builds tie, and a release showing a stale version never hides the next good one.
    [Fact]
    public void ChoosesTheGreatestNewerBuildOfTheChannel() {
        Assert.Equal(2, Choose(UpdateChannel.Development,
            new UpdateCandidate(1092, "0.11.92", null), new(1080, "0.11.80", null), new(1095, "0.11.95", "development"),
            new(1095, "0.11.95", null)));
        Assert.Equal(1, Choose(UpdateChannel.Development,
            new UpdateCandidate(1099, "0.10.1", null), new(1093, "0.11.93", null)));
        Assert.Equal(1, Answers.Query(new ChooseUpdateCandidate(DevicePlatform.Windows, UpdateChannel.Development,
            1090, "0.11.90", [new(1095, "0.11.95", null), new(1093, "0.11.93", null)], SkippedBuild: 1095)).Index);
        Assert.Null(Choose(UpdateChannel.Development, new UpdateCandidate(1090, "0.11.90", null), new(1080, "0.11.95", null)));
        Assert.Null(Choose(UpdateChannel.Development));
    }

    /// A release whose shown version the gate cannot read is never chosen,
    /// even with the greatest build, and the next good release is.
    [Fact]
    public void NeverChoosesAReleaseShowingAnUnreadableVersion() {
        Assert.Null(Choose(UpdateChannel.Development, new UpdateCandidate(1099, "0.11.99-beta", null)));
        Assert.Equal(1, Choose(UpdateChannel.Development,
            new UpdateCandidate(1099, "0.11.99\u200B", null), new UpdateCandidate(1095, "0.11.95", null)));
    }

    /// An untagged release belongs to every channel; a tagged one only to the
    /// channel of its name that takes its own releases.
    [Fact]
    public void KeepsTaggedReleasesToTheirChannel() {
        Assert.Null(Choose(UpdateChannel.Stable, new UpdateCandidate(1095, "0.11.95", "nightly"), new(1096, "0.11.96", "stable")));
        Assert.Equal(1, Choose(UpdateChannel.Stable, new UpdateCandidate(1096, "0.11.96", "development"), new(1095, "0.11.95", null)));
        Assert.Equal(0, Choose(UpdateChannel.Nightly, new UpdateCandidate(1095, "0.11.95", "nightly")));
        Assert.Null(Choose(UpdateChannel.Nightly, new UpdateCandidate(1095, "0.11.95", "development")));
        Assert.Null(Choose(UpdateChannel.Development, new UpdateCandidate(1095, "0.11.95", "Development")));
    }

    #endregion

    #region Actions - Channels

    private static UpdateChannelSelection Channels(UpdateChannel? packaged, UpdateChannel? previouslyPackaged,
        UpdateChannel? saved, DevicePlatform? platform = null, IReadOnlyList<UpdateChannel>? published = null) =>
        Answers.Query(new UpdateChannels(platform ?? DevicePlatform.Windows, published ?? UpdateChannel.All, packaged,
            previouslyPackaged, saved, UpdateChannel.Development));

    /// The person's offered choice holds while the build keeps the channel it
    /// was packaged for, and on the first launch that records one.
    [Fact]
    public void FollowsTheSavedChoiceWhileThePackagedChannelHolds() {
        var kept = Channels(UpdateChannel.Stable, UpdateChannel.Stable, UpdateChannel.Nightly);
        Assert.Same(UpdateChannel.Nightly, kept.Followed);
        Assert.False(kept.ForgetsSaved);
        Assert.Same(UpdateChannel.Nightly, Channels(UpdateChannel.Stable, null, UpdateChannel.Nightly).Followed);
    }

    /// Windows adopts the new packaged channel when it changes. The Mac
    /// keeps the person's saved choice.
    [Fact]
    public void AppliesThePlatformRuleWhenThePackagedChannelChanges() {
        var repackaged = Channels(UpdateChannel.Development, UpdateChannel.Stable, UpdateChannel.Nightly);
        Assert.Same(UpdateChannel.Development, repackaged.Followed);
        Assert.True(repackaged.ForgetsSaved);
        var mac = Channels(UpdateChannel.Stable, UpdateChannel.Nightly, UpdateChannel.Nightly, DevicePlatform.Desktop);
        Assert.Same(UpdateChannel.Nightly, mac.Followed);
        Assert.False(mac.ForgetsSaved);
        var kept = Channels(UpdateChannel.Development, UpdateChannel.Stable, UpdateChannel.Nightly, DevicePlatform.Mobile);
        Assert.Same(UpdateChannel.Nightly, kept.Followed);
        Assert.False(kept.ForgetsSaved);
    }

    /// Without an offered choice the build follows its packaged channel where
    /// offered, else the updater's fallback where offered, else nothing.
    [Fact]
    public void FallsBackThroughThePackagedChannelToTheFallback() {
        var developmentOnly = new[] { UpdateChannel.Development };
        Assert.Same(UpdateChannel.Stable, Channels(UpdateChannel.Stable, UpdateChannel.Stable, null).Followed);
        var unpublished = Channels(UpdateChannel.Stable, UpdateChannel.Stable, UpdateChannel.Nightly, published: developmentOnly);
        Assert.Same(UpdateChannel.Development, unpublished.Followed);
        Assert.Equal(developmentOnly, unpublished.Offered);
        Assert.Same(UpdateChannel.Development, Channels(null, null, null, published: developmentOnly).Followed);
        var none = Channels(UpdateChannel.Stable, null, UpdateChannel.Stable, published: [UpdateChannel.Nightly]);
        Assert.Same(UpdateChannel.Nightly, none.Offered.Single());
        Assert.Null(none.Followed);
    }

    /// Experimental is offered only by a build packaged for it, so a saved
    /// Experimental choice lapses in any other build.
    [Fact]
    public void OffersExperimentalOnlyToItsOwnBuilds() {
        Assert.Contains(UpdateChannel.Experimental, Channels(UpdateChannel.Experimental, UpdateChannel.Experimental, null).Offered);
        var other = Channels(UpdateChannel.Stable, UpdateChannel.Stable, UpdateChannel.Experimental);
        Assert.DoesNotContain(UpdateChannel.Experimental, other.Offered);
        Assert.Same(UpdateChannel.Stable, other.Followed);
    }

    [Fact]
    public void LinksReleasesToThePagesTheirPlatformAndChannelPublish() {
        const string root = "https://github.com/0xCUB3/ohm/releases";
        const string version = "0.11.110";
        Assert.Equal($"{root}/windows/development/{version}/",
            Answers.Query(new ReleaseNotesPage(DevicePlatform.Windows, version, UpdateChannel.Development.Name)));
        Assert.Equal($"{root}/windows/development/{version}/",
            Answers.Query(new ReleaseNotesPage(DevicePlatform.Windows, version, null)));
        Assert.Equal($"{root}/mac/development/{version}/",
            Answers.Query(new ReleaseNotesPage(DevicePlatform.Desktop, version, UpdateChannel.Experimental.Name)));
        Assert.Equal($"{root}/mac/stable/{version}/",
            Answers.Query(new ReleaseNotesPage(DevicePlatform.Desktop, version, UpdateChannel.Stable.Name)));
        Assert.Equal($"{root}/ios/app-store/{version}/",
            Answers.Query(new ReleaseNotesPage(DevicePlatform.Mobile, version, "app-store")));
        Assert.Equal($"{root}/ios/testflight/{version}/",
            Answers.Query(new ReleaseNotesPage(DevicePlatform.Mobile, version, null)));
    }

    #endregion
}
