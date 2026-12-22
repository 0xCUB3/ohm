using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Lists the extensions of Space `SpaceId`'s profile: the core publishes the
/// list it keeps as `InstalledExtensionsChanged`, and hears what each engine
/// that runs the profile keeps. An engine that has not started stays so.
public sealed record ListExtensions(Guid SpaceId) : ExtensionIntent {
    #region Actions - Extensions

    /// Refused as `Extensions.Reachable` refuses the Space.
    internal override void Apply(Extensions extensions, ChangeFeed changes, Action<Engine, EngineCommand> issue) =>
        extensions.List(extensions.Reachable(SpaceId).Space.ProfileId, changes, issue);

    #endregion
}
