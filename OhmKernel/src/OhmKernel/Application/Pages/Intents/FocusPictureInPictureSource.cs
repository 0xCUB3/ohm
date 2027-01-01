using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The app regained focus on a video source or the person explicitly asked
/// to hide the floating video, even if its tab stays in the background.
public sealed record FocusPictureInPictureSource(Guid PageId, bool Explicit = false) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        var page = pages.Known(PageId);
        if (Explicit) {
            if (page.ShowsPictureInPicture) turn.Issue(page.Engine, new ExitPictureInPicture(page.Id));
            return;
        }
        pages.EndPictureInPicture(page, pages.IsShown(page), turn.Issue);
    }

    #endregion
}
