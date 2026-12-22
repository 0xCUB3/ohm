using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Makes `Change` to the extension `ExtensionId` of Space `SpaceId`'s profile,
/// which every Space browsing with that profile shares. Every engine that runs
/// the profile makes it now, and any other when it next does.
public sealed record ChangeExtension(Guid SpaceId, string ExtensionId, ExtensionChange Change) : ExtensionIntent {
    #region Actions - Extensions

    /// Refused as `Extensions.Change` refuses it.
    internal override void Apply(Extensions extensions, ChangeFeed changes, Action<Engine, EngineCommand> issue) =>
        extensions.Change(SpaceId, ExtensionId, kept => kept.Changed(Change), changes, issue);

    #endregion
}
