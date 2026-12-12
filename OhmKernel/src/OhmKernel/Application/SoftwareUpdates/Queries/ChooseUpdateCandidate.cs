using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Which release of those a feed lists the updater offers: the one with the
/// greatest build among those that belong to `Channel` (`UpdateChannel.Accepts`)
/// and are newer than the running build (`UpdateIsNewer`), the first listed
/// where builds tie, or none. A release with a bad version is passed over
/// rather than hiding the next good one. The updater's parser keeps each
/// release's address, length and signature; only what decides the choice is
/// asked.
public sealed record ChooseUpdateCandidate(DevicePlatform Platform, UpdateChannel Channel, long RunningBuild,
    string? RunningVersion, IReadOnlyList<UpdateCandidate> Candidates, long? SkippedBuild = null)
    : StandaloneQuery<UpdateCandidateChoice> {
    #region Actions - Answering

    internal override UpdateCandidateChoice Answer(StandaloneContext context) {
        int? chosen = null;
        for (int index = 0; index < Candidates.Count; index++) {
            var candidate = Candidates[index];
            if (candidate.Build == SkippedBuild) continue;
            if (!Channel.Accepts(candidate.Tag)) continue;
            if (!new UpdateIsNewer(Platform, RunningBuild, RunningVersion, candidate.Build, candidate.Version).IsNewer) continue;
            if (chosen is { } best && Candidates[best].Build >= candidate.Build) continue;
            chosen = index;
        }
        return new(chosen);
    }

    #endregion
}
