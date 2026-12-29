using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Ends one consumer’s hold and rechecks the original idle deadline.
public sealed record ReleasePageResidency(Guid PageId, Guid Token) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        if (pages.Known(PageId).ReleaseResidency(Token)) pages.KeepWithinLiveBudget(turn);
    }

    #endregion
}
