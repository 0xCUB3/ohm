using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Adds the filter list `Text` holds, on, for every Space that blocks: one the
/// person pasted, or opened from a file. It keeps its own title, or `Name` when
/// it has none, and never updates. Refused for text without a filter rule or
/// too large to use, and past the most lists the core keeps.
[MessageLimit(MessageLimitAttribute.SessionBytes)]
public sealed record AddFilterListText(Guid Id, string Name, string Text) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.AddFilterListText(this);

    #endregion
}
