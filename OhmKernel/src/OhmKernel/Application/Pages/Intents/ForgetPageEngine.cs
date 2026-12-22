using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Undoes the engine the person chose for the page's site and takes the page
/// back to the engine the site opens on without it, honoring the page's
/// before-unload decision as `RehostPage` does. A page already there stays.
/// In a private Space this undoes the session's choice alone. Refused when the
/// page is not open, or its Space is locked or being deleted.
public sealed record ForgetPageEngine(Guid PageId) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        var page = pages.Known(PageId);
        pages.Hosting(pages.Device.Workspace(page.WorkspaceId), page.SpaceId);
        if (page.Live.Address is not { } address || new WebAddress(address).Origin is not { } origin) return;
        if (pages.Usual(page.SpaceId, origin) is { } usual && !ReferenceEquals(usual, page.Engine))
            turn.Closing.Move(page, usual, address, RehostReason.PersonAsked, turn, pages.Device.Unchoose);
        else
            pages.Device.Unchoose(page.SpaceId, origin);
    }

    #endregion
}
