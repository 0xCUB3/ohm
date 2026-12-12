using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The address of the release's notes. `Channel` is the running build's
/// packaged channel for About and launch, or the offered release's channel.
public sealed record ReleaseNotesPage(DevicePlatform Platform, string Version, string? Channel) : StandaloneQuery<string> {
    #region Actions - Answering

    internal override string Answer(StandaloneContext context) => Platform.Updates.ReleaseNotesAddress(Version, Channel);

    #endregion
}
