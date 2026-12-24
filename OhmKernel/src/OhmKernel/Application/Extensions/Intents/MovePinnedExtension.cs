using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Moves the extension `ExtensionId` of Space `SpaceId`'s profile to just
/// before the extension `BeforeExtensionId` in the toolbar, or last when that
/// is null. Every Space browsing with the profile shows its extensions in that
/// order, whichever engine shows the page.
public sealed record MovePinnedExtension(Guid SpaceId, string ExtensionId, string? BeforeExtensionId) : ExtensionIntent {
    #region Actions - Extensions

    /// Refused as `Extensions.Reachable` refuses the Space, and with
    /// `UnknownExtension` for an extension the profile does not have. A move
    /// onto the extension itself changes nothing.
    internal override void Apply(Extensions extensions, ChangeFeed changes, Action<Engine, EngineCommand> issue) =>
        extensions.Move(SpaceId, ExtensionId, BeforeExtensionId, changes, issue);

    #endregion
}
