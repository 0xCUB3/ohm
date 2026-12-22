using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A document in a page asked for a permission Ohm records, which waits for
/// the core's `SettlePermission`. The core answers from the Space's choices
/// when they hold one, then from what the person already answered this
/// document, and asks the person only when neither does. A capability
/// the system asks about itself is never asked twice: unless the Space blocks
/// it, the request goes on to the system's own question.
public sealed record PermissionRequested(Guid PromptId, Guid PageId, PermissionQuestion Question) : PromptEvent(PromptId) {
    #region Actions - Prompts

    /// A request the Space's choices answer is answered without asking.
    internal override void Apply(Prompts prompts, Engine engine, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        if (prompts.Raised(engine, PromptId, PageId, Question, new SettlePermission(PromptId, Grants: false, Remembers: false), issue,
                Request, page => Answer(prompts.Decision(page.SpaceId, Question), page)))
            changes.Publish(new PermissionAsked(PromptId, PageId, Question));
    }

    /// What the Space's `decision`, or the answer `page` holds, answers
    /// without asking the person, or null when the person must be asked.
    private SettlePermission? Answer(SitePermissionDecision decision, Page page) =>
        !decision.Asks ? new(PromptId, decision.Grants, decision.IsPersistent)
        : Question.Permission.IsAskedBySystem ? new(PromptId, Grants: true, Remembers: false)
        : page.Held(Question) is { } grants && (grants || !page.Engine.Kind.CountsRefusals) ? new(PromptId, grants, Remembers: false)
        : null;

    #endregion

    #region Actions - Describing

    /// The request as Site Controls' `SiteControlsWaitingItem` shows it on its
    /// page: what the site asks, the site, and the site it asks from inside
    /// when that is another; Deny, then Allow, each named in full for
    /// assistive technologies and neither pressed by Return or Escape; and the
    /// choice to remember the answer in the Space, which starts chosen.
    private PromptSurface Request(PromptContext context) {
        var origin = context.Platform.Prompts.ShowsFullPermissionOrigins ? PromptLiteral.FullPermissionOrigin : PromptLiteral.Origin;
        var site = origin.Text(Question.Origin.DisplayName);
        var permission = new PromptPermissionTitleText(Question.Permission);
        PromptText detail = Question.Origin == Question.TopLevelOrigin
            ? site : PromptLabel.PermissionFrame.Pairing(site, origin.Text(Question.TopLevelOrigin.DisplayName));
        var dismissal = context.Platform.Prompts.DescribesPermissionDismissal
            ? context.Answering(new AnswerPermission(PromptId, Grants: false, Remembers: false)) : null;
        return new AnchoredPermissionPrompt(PageId, new(new PromptPermissionQuestionText(Question.Permission), [detail], [
            new(PromptLabel.Deny.Plain(), PromptLabel.DenyPermission.Pairing(site, permission), IsDestructive: false, IsDefault: false,
                AnswersEscape: false, new PromptSubmitPermissionMove(context.Owner.WindowId, PromptId, Grants: false)),
            new(PromptLabel.Allow.Plain(), PromptLabel.AllowPermission.Pairing(site, permission), IsDestructive: false, IsDefault: false,
                AnswersEscape: false, new PromptSubmitPermissionMove(context.Owner.WindowId, PromptId, Grants: true),
                IsProminent: context.Platform.Prompts.DescribesPermissionDismissal)
        ], Warns: false), Question.Permission.Symbol, PromptLabel.RememberPermission.Naming(context.Space), Remembers: true, dismissal);
    }

    #endregion
}
