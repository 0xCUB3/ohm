namespace OhmKernel.Contracts;

/// Whether a platform offers updates and release notes, and which releases it accepts.
internal sealed class UpdateRules {
    #region Static Variables

    private const string ReleaseNotesRoot = "https://github.com/0xCUB3/ohm/releases";

    #endregion

    #region Variables

    /// Whether Ohm checks for and installs its own updates on this platform,
    /// as the Mac and Windows do; on iPhone and iPad, the App Store and
    /// TestFlight deliver updates. The core's own rule, which no platform reads.
    internal bool SupportsSoftwareUpdates { get; }

    /// Whether About links to this build's release notes on Ohm's site,
    /// where the platform ships a release-notes channel. The core's own rule,
    /// which no platform reads.
    internal bool SupportsReleaseNotes { get; }

    /// Whether the updater forgets the channel the person chose when a build
    /// packaged for another channel replaces the one they chose it in, and
    /// follows the new build's channel, as the Mac's
    /// `BrowserSoftwareUpdateService.launchChannel` does
    /// (BrowserSoftwareUpdateService.swift:155-178). Windows follows the Mac;
    /// iPhone and iPad have no updater (`SupportsSoftwareUpdates`). The core's
    /// own rule, which no platform reads.
    internal bool ResetsChannelWhenRepackaged { get; }

    /// Whether the updater refuses a release whose shown version is not
    /// newer than the running one's, where both spell comparable versions,
    /// even when its build number is greater, as the Mac's
    /// `BrowserSoftwareUpdateUserDriver.isNewerThanRunning` refuses a stale
    /// offer (BrowserSoftwareUpdateUserDriver.swift:350-358). Windows follows
    /// the Mac; iPhone and iPad have no updater. The core's own rule, which no
    /// platform reads.
    internal bool RefusesOlderDisplayedVersion { get; }

    private string ReleasePagePlatform { get; }
    private ReleasePageChannel DefaultReleasePageChannel { get; }
    private IReadOnlyList<ReleasePageChannel> ReleasePageChannels { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal UpdateRules(
        bool supportsSoftwareUpdates,
        bool supportsReleaseNotes,
        bool resetsChannelWhenRepackaged,
        bool refusesOlderDisplayedVersion,
        string releasePagePlatform,
        ReleasePageChannel defaultReleasePageChannel,
        IReadOnlyList<ReleasePageChannel> releasePageChannels) {
        SupportsSoftwareUpdates = supportsSoftwareUpdates;
        SupportsReleaseNotes = supportsReleaseNotes;
        ResetsChannelWhenRepackaged = resetsChannelWhenRepackaged;
        RefusesOlderDisplayedVersion = refusesOlderDisplayedVersion;
        ReleasePagePlatform = releasePagePlatform;
        DefaultReleasePageChannel = defaultReleasePageChannel;
        ReleasePageChannels = releasePageChannels;
    }

    #endregion

    #region Actions - Release Pages

    /// The page of a release on the update channel that shipped it, or on
    /// this platform's default when the build names no matching channel.
    internal string ReleaseNotesAddress(string version, string? channel) {
        var releaseChannel = ReleasePageChannels.FirstOrDefault(candidate => candidate.Matches(channel))
            ?? DefaultReleasePageChannel;
        var path = $"{ReleaseNotesRoot}/{ReleasePagePlatform}/{releaseChannel.Name}/";
        return version is "" or "." or ".." ? path : $"{path}{Uri.EscapeDataString(version)}/";
    }

    #endregion
}
