using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Whether a release a feed offers is newer than the build that runs, so the
/// updater may offer it and, asked again just before, install it: its build
/// number must be greater than the running build's, and where `Platform`
/// refuses an older shown version (`DevicePlatform.Updates.RefusesOlderDisplayedVersion`)
/// and both builds show a version, its version must be one the gate can read
/// (`DisplayedVersion`) and follow the running one, as the Mac's updater
/// refuses a stale offer. An equal or older build, or a
/// build number no release has, is never newer. The answer only ever
/// refuses: the updater still checks the downloaded file's length and
/// signature itself before anything runs.
public sealed record UpdateIsNewer(DevicePlatform Platform, long RunningBuild, string? RunningVersion, long OfferedBuild,
    string? OfferedVersion) : StandaloneQuery<bool> {
    #region Variables

    internal bool IsNewer =>
        RunningBuild >= 0 && OfferedBuild > RunningBuild &&
        !(Platform.Updates.RefusesOlderDisplayedVersion && DisplayedVersion.Regresses(OfferedVersion, RunningVersion));

    #endregion

    #region Actions - Answering

    internal override bool Answer(StandaloneContext context) => IsNewer;

    #endregion
}
