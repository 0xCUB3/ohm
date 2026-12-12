using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The WebKit content-rule source of the compiled list `Identifier`, for a
/// rule-list store that does not hold it yet. Refused for an identifier the
/// core no longer holds.
public sealed record ContentRuleListSource(string Identifier) : Query<ContentRuleList> {
    #region Actions - Answering

    /// The library reads the source from its folder under its own lock, never
    /// the core's.
    internal override bool AnsweredUnderLock => false;

    internal override ContentRuleList Answer(OhmApp app) => app.Filters.Source(Identifier);

    #endregion
}
