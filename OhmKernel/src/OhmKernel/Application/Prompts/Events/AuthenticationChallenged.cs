using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A server a page loads from asked for a user name and password; the load
/// waits for the core's `SettleAuthentication`.
public sealed record AuthenticationChallenged(Guid PromptId, Guid PageId, AuthenticationQuestion Question) : PromptEvent(PromptId) {
    #region Actions - Prompts

    internal override void Apply(Prompts prompts, Engine engine, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        var decline = new SettleAuthentication(PromptId, Credential: null);
        if (prompts.Raised(engine, PromptId, PageId, Question, decline, issue, SignIn))
            changes.Publish(new AuthenticationAsked(PromptId, PageId, Question));
    }

    #endregion

    #region Actions - Describing

    /// The sign-in as `BrowserDialogPresenter.presentHTTPAuthentication` shows
    /// it: headed by the server, then its realm where it named one, whose
    /// Space the sign-in belongs to, whether the server refused an earlier
    /// answer, and a warning over a connection that is not secure, which
    /// draws the whole question as a warning. Sign In sends the fields and is
    /// the default; Cancel answers with no credential and answers Escape. It
    /// holds nothing the person types and suggests no user name.
    private PromptSurface SignIn(PromptContext context) {
        var scheme = Uri.TryCreate(Question.Url, UriKind.Absolute, out var address) ? address.Scheme : null;
        var secure = WebScheme.Spelled(scheme)?.IsSecure == true;
        List<PromptText> paragraphs = [];
        if (Question.Realm is { Length: > 0 } realm) paragraphs.Add(PromptLabel.Realm.Naming(PromptLiteral.Realm.Text(realm)));
        paragraphs.Add(context.Platform.SignInScope(secure).Naming(context.Space));
        if (Question.PreviousFailures > 0) paragraphs.Add(PromptLabel.CredentialsRejected.Plain());
        if (!secure) paragraphs.Add(PromptLabel.InsecureSignIn.Plain());
        return new SignInPrompt(new(PromptLabel.SignInSource.Naming(new AuthenticationSource(Question.Host, Question.Port, scheme).Shown()),
            paragraphs, [
                new(PromptLabel.SignIn.Plain(), AccessibilityTitle: null, IsDestructive: false, IsDefault: true, AnswersEscape: false,
                    new PromptSubmitSignInMove(context.Owner.WindowId, PromptId)),
                new(PromptLabel.Cancel.Plain(), AccessibilityTitle: null, IsDestructive: false, IsDefault: false, AnswersEscape: true,
                    context.Answering(new AnswerAuthentication(PromptId, Credential: null)))
            ], Warns: !secure), PromptLabel.Username.Plain(), PromptLabel.Password.Plain());
    }

    #endregion
}
