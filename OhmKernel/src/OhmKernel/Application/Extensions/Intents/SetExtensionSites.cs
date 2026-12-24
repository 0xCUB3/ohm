using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Lets the extension `ExtensionId` of Space `SpaceId`'s profile use the
/// websites `Access` names, in every engine that runs it. One that asks for no
/// website changes nothing.
public sealed record SetExtensionSites(Guid SpaceId, string ExtensionId, ExtensionSiteAccess Access) : ExtensionIntent {
    #region Actions - Extensions

    /// Refused as `Extensions.Change` refuses it.
    internal override void Apply(Extensions extensions, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        var access = Access.Canonical();
        extensions.Change(SpaceId, ExtensionId, kept => kept.Allowing(access), changes, issue);
    }

    #endregion
}
