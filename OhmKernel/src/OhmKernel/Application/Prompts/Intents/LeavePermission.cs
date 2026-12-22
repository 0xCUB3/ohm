using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A site's permission request ends without the person's answer: nothing
/// could show it, or the system refused what they allowed. The request is
/// refused, and nothing is held or remembered, so the site may ask again.
public sealed record LeavePermission(Guid PromptId) : PromptIntent(PromptId) {
    #region Actions - Prompts

    internal override void Apply(OhmApp app, ChangeFeed changes) =>
        app.Prompts.Answer<PermissionQuestion>(PromptId, new SettlePermission(PromptId, Grants: false, Remembers: false), changes, app.Issue);

    #endregion
}
