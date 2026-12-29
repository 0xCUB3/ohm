using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Keeps a live page resident for one consumer until release or page closure.
public sealed record AcquirePageResidency(Guid PageId, Guid Token) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        pages.Known(PageId).AcquireResidency(Token);
    }

    #endregion
}
