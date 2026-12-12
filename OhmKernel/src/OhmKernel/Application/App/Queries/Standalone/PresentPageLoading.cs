using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Whether a visible page still waits for its first committed document to paint.
/// HasPainted also covers a committed page that has reached its first-paint deadline.
public sealed record PresentPageLoading(bool IsPresented, bool HasFailure, bool HasCommittedDocument,
    bool HasPainted, bool IsLoading, bool HasPendingNavigation) : StandaloneQuery<PageLoadingPresented> {
    #region Actions - Answering

    internal override PageLoadingPresented Answer(StandaloneContext context) {
        if (!IsPresented || HasFailure) return new(WaitsForPaint: false, RevealsDocument: false);
        if (HasCommittedDocument && HasPainted) return new(WaitsForPaint: false, RevealsDocument: true);
        return new(WaitsForPaint: IsLoading || HasPendingNavigation || HasCommittedDocument, RevealsDocument: false);
    }

    #endregion
}
