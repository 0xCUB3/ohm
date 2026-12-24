using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The person pressed `Control` on the page, in its document or in a frame of
/// `Frame`'s, while it showed `Sight`. It may set out to sign them in.
public sealed record PressSignIn(Guid PageId, CredentialOrigin Frame, SignInSight Sight, string? Control) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        var page = pages.Known(PageId);
        pages.Watch(page, turn.Changes, watch => watch.Press(page, Frame.Validated(), Sight, Control, pages.Clock.Now));
    }

    #endregion
}
