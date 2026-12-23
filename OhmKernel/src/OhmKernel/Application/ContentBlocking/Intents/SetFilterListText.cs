using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Replaces the rules of a filter list the person added as text. Refused for
/// text without a filter rule or too large to use.
[MessageLimit(MessageLimitAttribute.SessionBytes)]
public sealed record SetFilterListText(Guid Id, string Text) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.SetFilterListText(Id, Text);

    #endregion
}
