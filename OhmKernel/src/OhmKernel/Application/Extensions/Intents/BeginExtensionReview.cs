using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Installs the extension `ExtensionId` as install `InstallId`, as `InstallExtension` does, for a review the window
/// `WindowId` shows for the person: in Space `SpaceId`, then in each of
/// `CopySpaceIds`, which the person's consent may replace. A review begun
/// from Settings names no page; one begun from a store listing names the
/// listing's page `PageId`, which must be in that window and Space. The window's `WindowPromptQueue` lists the review and its consent.
/// Before the person consents, the window closing, or the listing's page
/// going or moving to another window or Space, cancels the install;
/// after consent it finishes the copies the person chose.
public sealed record BeginExtensionReview(Guid InstallId, Guid WindowId, Guid SpaceId, Guid? PageId, string ExtensionId,
    IReadOnlyList<Guid> CopySpaceIds) : ExtensionIntent {
    #region Actions - Extensions

    /// Refused as `Extensions.Reachable` refuses the Space, with
    /// `WindowNotOpen` for a window not open over the person's own
    /// workspace, and with `ExtensionReviewPageMismatch` for a listing's page
    /// that is not there.
    internal override void Apply(Extensions extensions, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        var (space, engine) = extensions.Reachable(SpaceId);
        var owner = new PromptOwner(extensions.PersonalWorkspaceId, WindowId, space.Id, PageId, IsExtensionReview: true);
        extensions.Review(new ExtensionInstall(InstallId, engine, space.Id, ExtensionId, CopySpaceIds, preApproved: false, owner), space,
            changes, issue);
    }

    #endregion
}
