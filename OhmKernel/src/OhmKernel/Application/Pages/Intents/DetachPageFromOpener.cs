using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The page `PageId` names, which its engine opened by itself (`PageOffered`),
/// came from a link that gives it no `window.opener`, as `target="_blank"`
/// does. Nothing ties it to its opener's engine, so it follows the engine
/// chosen for each site it heads to. A page the core no longer hosts changes
/// nothing.
public sealed record DetachPageFromOpener(Guid PageId) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        if (pages.Hosted(PageId) is not { SignIn.Stage: SignInStage.None } page
            || page.OpeningLink is not (Page.LinkOpening.Offered or Page.LinkOpening.Committed)) return;
        bool committed = page.OpeningLink == Page.LinkOpening.Committed;
        page.LeaveOpenersEngine();
        // WebKit tells us before the first navigation. A native engine can
        // already be loading the link or have committed it by the time we know.
        var address = committed ? page.DocumentAddress : page.Live.PendingUrl ?? page.Live.Url;
        if (page.Phase == PagePhase.Live && address is not null) pages.Head(page, address, redirected: false, turn);
        if (committed) page.EndOpeningLink();
    }

    #endregion
}
