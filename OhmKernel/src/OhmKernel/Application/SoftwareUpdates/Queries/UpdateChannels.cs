using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The channels an installed build offers and the one its updater follows,
/// chosen at launch from what the updater knows: the channels whose feeds
/// it can read (`Published`), the channel this build was packaged for, the
/// one the build before it was packaged for (null before any build
/// recorded it), the channel the person chose, and the updater's own
/// fallback. A build offers each published channel that is not offered only
/// to builds packaged for it (`UpdateChannel.IsOfferedBy`). It follows the
/// person's offered choice, else its packaged channel where offered, else the
/// fallback where offered, else none, and then has no updates to follow.
/// Where `Platform` resets the choice when a build packaged for another
/// channel replaces the last (`DevicePlatform.Updates.ResetsChannelWhenRepackaged`),
/// that build forgets the person's choice. It also forgets choices restricted
/// to a different package.
public sealed record UpdateChannels(DevicePlatform Platform, IReadOnlyList<UpdateChannel> Published,
    UpdateChannel? Packaged, UpdateChannel? PreviouslyPackaged, UpdateChannel? Saved, UpdateChannel? Fallback)
    : StandaloneQuery<UpdateChannelSelection> {
    #region Actions - Answering

    internal override UpdateChannelSelection Answer(StandaloneContext context) {
        IReadOnlyList<UpdateChannel> offered = [.. UpdateChannel.All.Where(channel =>
            Published.Contains(channel) && channel.IsOfferedBy(Packaged))];
        bool repackaged = Platform.Updates.ResetsChannelWhenRepackaged && PreviouslyPackaged is not null &&
            PreviouslyPackaged != Packaged;
        var saved = repackaged ? null : Saved;
        var followed = new[] { saved, Packaged, Fallback }.FirstOrDefault(channel => channel is not null && offered.Contains(channel));
        return new(offered, followed, repackaged || Saved?.IsOfferedBy(Packaged) == false);
    }

    #endregion
}
