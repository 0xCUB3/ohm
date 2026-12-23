using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What the settings tell of the filter list `Id` beyond its state.
public sealed record GetFilterListDetails(Guid Id) : Query<FilterListDetails> {
    #region Actions - Answering

    /// Read outside the core's lock, since a list runs to megabytes.
    internal override bool AnsweredUnderLock => false;

    internal override FilterListDetails Answer(OhmApp app) => app.Filters.Details(Id);

    #endregion
}
