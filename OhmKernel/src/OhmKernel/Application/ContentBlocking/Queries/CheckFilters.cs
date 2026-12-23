using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Which lines of `Text`, in the lists' syntax, Ohm can't use, and why.
public sealed record CheckFilters(string Text) : Query<IReadOnlyList<FilterProblem>> {
    #region Actions - Answering

    /// Read outside the core's lock, since a list runs to megabytes.
    internal override bool AnsweredUnderLock => false;

    internal override IReadOnlyList<FilterProblem> Answer(OhmApp app) => ContentFilter.ProblemsIn(Text);

    #endregion
}
