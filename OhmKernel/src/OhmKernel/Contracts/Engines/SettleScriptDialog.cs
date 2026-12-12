namespace OhmKernel.Contracts;

/// Closes a script dialog as the person answered it, or declined when no one
/// could. It describes itself without the text the person typed.
public sealed record SettleScriptDialog(Guid PromptId, bool Accepted, [property: Sensitive] string? Text) : EngineCommand {
    #region Actions - Description

    /// The command without its text.
    public override string ToString() => $"SettleScriptDialog {{ PromptId = {PromptId}, Accepted = {Accepted}, Text = <redacted> }}";

    #endregion
}
