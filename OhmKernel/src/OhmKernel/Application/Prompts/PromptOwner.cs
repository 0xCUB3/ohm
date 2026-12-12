using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Who a waiting question belongs to: the workspace, window and Space of the
/// page that asked it, recorded from the core's own page when it asks; of the
/// page a download began on, or the window over its Space; or of the window
/// and Space an extension's review began in, with the store listing's page
/// when it began on one. Only that window shows and answers the question.
/// `IsExtensionReview` includes the consent owned by the review.
internal sealed record PromptOwner(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid? PageId, bool IsExtensionReview = false) {
    #region Actions - Pages

    /// The owner of what `page` asks now.
    public static PromptOwner Of(Page page) => new(page.WorkspaceId, page.WindowId, page.SpaceId, page.Id);

    /// Whether `page` still lives where it did when its question was asked:
    /// the same workspace, window and Space.
    public bool StillHolds(Page page) => page.WorkspaceId == WorkspaceId && page.WindowId == WindowId && page.SpaceId == SpaceId;

    #endregion
}
