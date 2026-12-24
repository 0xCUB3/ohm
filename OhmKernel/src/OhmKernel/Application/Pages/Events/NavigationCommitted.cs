using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A page's navigation took effect at `Url`. A new document begins a record
/// of its own; a move within the document begins one only when it reaches
/// another page, since a fragment is part of the page it names.
public sealed record NavigationCommitted(Guid PageId, string Url, bool SameDocument) : PageEvent(PageId) {
    #region Actions - Pages

    internal override void Apply(Pages pages, Page page, PageTurn turn) {
        var replays = page.History.Replays(Url);
        pages.Update(page, turn.Changes, () => page.Commit(Url, SameDocument));
        pages.Watch(page, turn.Changes, watch => watch.Head(page, Url, commits: true, replays, pages.Clock.Now));
    }

    #endregion
}
