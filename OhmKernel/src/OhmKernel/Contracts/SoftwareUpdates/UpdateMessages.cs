namespace OhmKernel.Contracts;

#region Channels

/// The channels an installed build offers and the one its updater follows,
/// as `UpdateChannels` chooses them at launch.
/// `Offered`: the channels the picker offers, in its order.
/// `Followed`: the channel the updater follows, or null when the build offers none, so it has no updates to follow.
/// `ForgetsSaved`: whether the updater forgets the channel the person chose, because this build was packaged for
/// another channel than the build before it.
public sealed record UpdateChannelSelection(IReadOnlyList<UpdateChannel> Offered, UpdateChannel? Followed, bool ForgetsSaved);

#endregion

#region Candidates

/// One release a feed lists, as the updater's own parser read it after
/// checking its platform, address, length and signature, which stay with the
/// updater: only what decides whether to offer it.
/// `Build`: the release's build number, which orders releases.
/// `Version`: the version the release shows, exactly as the feed spells it before any cleaning for display, or
/// null when it spells none.
/// `Tag`: the channel the feed tags the release with, or null for a release of every channel.
public sealed record UpdateCandidate(long Build, string? Version, string? Tag);

/// Which of the candidates `ChooseUpdateCandidate` was asked about the updater offers.
/// `Index`: the chosen candidate's position in the list asked about, or null when none is newer.
public sealed record UpdateCandidateChoice(int? Index);

#endregion
