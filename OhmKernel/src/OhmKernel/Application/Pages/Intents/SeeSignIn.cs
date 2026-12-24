using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The page shows `Sight` while it signs in with a provider: on the provider's
/// page, the account, and back on the site's, whether it worked.
public sealed record SeeSignIn(Guid PageId, SignInSight Sight) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        var page = pages.Known(PageId);
        pages.Watch(page, turn.Changes, watch => {
            if (watch.See(page, Sight, pages.Clock.Now) is { } signIn)
                turn.Changes.Publish(new SignedInWithProvider(page.Id, page.SpaceId, signIn));
        });
    }

    #endregion
}
