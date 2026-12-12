using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The person answered a script dialog: whether they accepted it, and the text
/// a prompt dialog took, which it describes itself without.
public sealed record AnswerScriptDialog(Guid PromptId, bool Accepted, [property: Sensitive] string? Text) : PromptIntent(PromptId) {
    #region Actions - Prompts

    internal override void Apply(OhmApp app, ChangeFeed changes) =>
        app.Prompts.Answer<ScriptDialogQuestion>(PromptId, new SettleScriptDialog(PromptId, Accepted, Text), changes, app.Issue);

    #endregion

    #region Actions - Description

    public override string ToString() => $"AnswerScriptDialog {{ PromptId = {PromptId}, Accepted = {Accepted}, Text = <redacted> }}";

    #endregion
}
