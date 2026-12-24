using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The person answered a site's permission request: whether it `Grants` it,
/// and whether the Space `Remembers` that for the site's later requests, which
/// the core records as the Space's choice in the same step. An answer the
/// Space does not remember holds for the document that asked, until its page
/// shows another one or closes. `LeavePermission` ends a request the person
/// never answered.
public sealed record AnswerPermission(Guid PromptId, bool Grants, bool Remembers) : PromptIntent(PromptId) {
    #region Actions - Prompts

    /// A permission the person answers to remember becomes the Space's choice
    /// in the same step, unless the Space locked while the prompt waited. A
    /// block the Space took while the prompt waited outranks the answer, which
    /// then records nothing.
    internal override void Apply(OhmApp app, ChangeFeed changes) {
        var prompts = app.Prompts;
        var (prompt, permission) = prompts.Prompt<PermissionQuestion>(PromptId);
        if (prompts.Asking(prompt.PageId) is { } asking && prompts.Decision(asking.SpaceId, permission) is { Denies: true } blocked) {
            prompts.Settle(PromptId, changes);
            var remembers = blocked.IsPersistent && (Grants || Remembers || !app.Device.Platform.Prompts.HonorsOneTimeDenials);
            app.Issue(prompt.Engine, new SettlePermission(PromptId, Grants: false, remembers));
            return;
        }
        if (Remembers && prompts.Asking(prompt.PageId) is { } page && permission.Origin.IsValid) {
            var decision = Grants ? SitePermissionDecision.GrantPersistently : SitePermissionDecision.DenyPersistently;
            try {
                app.Device.Handle(new DecideSitePermission(page.SpaceId, permission.Origin, permission.Permission, Detail: null, decision),
                    app.DeviceTurn(changes));
            } catch (Rejected) {
                // A Space that locked keeps nothing; the request is still answered.
            }
        }
        if (!Remembers && prompts.Asking(prompt.PageId) is { } shown && shown.Documents == prompt.Document) shown.Hold(permission, Grants);
        prompts.Settle(PromptId, changes);
        app.Issue(prompt.Engine, new SettlePermission(PromptId, Grants, Remembers));
    }

    #endregion
}
