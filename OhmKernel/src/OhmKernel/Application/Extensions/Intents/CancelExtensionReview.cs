using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Puts away install `InstallId`'s review, as the person pressing its button in
/// the window `WindowId` does. Cancel stops its download, the question it waits on and the
/// copies still to go. The core stops it only while that window lists the
/// review, by the rule `PromptWindow.Lists` keeps for every question: a
/// review the window does not show now, or one no window reviews, is refused
/// with `ExtensionReviewNotInWindow`, changing nothing. Acknowledging an
/// ended install removes its review without touching the engine.
public sealed record CancelExtensionReview(Guid WindowId, Guid InstallId) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => {
        var window = PromptWindow.Of(app, WindowId);
        if (app.Extensions.Acknowledge(InstallId, window, changes)) return;
        if (app.Extensions.Running(InstallId) is not { } install) return;
        if (install.Owner is not { } owner || !window.Lists(owner)) throw new Rejected(new ExtensionReviewNotInWindow(InstallId, WindowId));
        app.Extensions.Cancel(InstallId, changes, app.Issue);
    });

    #endregion
}
