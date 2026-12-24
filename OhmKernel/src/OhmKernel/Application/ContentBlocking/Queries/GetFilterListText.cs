using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The rules of the filter list `Id` as the device holds them, or empty for a
/// list it holds no copy of.
public sealed record GetFilterListText(Guid Id) : Query<string> {
    #region Actions - Answering

    /// Read outside the core's lock, since a list runs to megabytes.
    internal override bool AnsweredUnderLock => false;

    internal override string Answer(OhmApp app) => app.Filters.Text(Id) ?? "";

    #endregion
}
