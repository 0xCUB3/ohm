using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A document in a page opened a script dialog, which waits for the core's
/// `SettleScriptDialog`.
public sealed record ScriptDialogOpened(Guid PromptId, Guid PageId, ScriptDialogQuestion Question) : PromptEvent(PromptId) {
    #region Actions - Prompts

    /// Its window shows it as `ScriptDialogSurface` shows its kind.
    internal override void Apply(Prompts prompts, Engine engine, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        var surface = ScriptDialogSurface.Of(Question.Kind);
        if (prompts.Raised(engine, PromptId, PageId, Question, new SettleScriptDialog(PromptId, Accepted: false, Text: null), issue,
                context => surface.Surface(Question, context), asksToLeavePage: surface.AsksToLeavePage))
            changes.Publish(new ScriptDialogAsked(PromptId, PageId, Question));
    }

    #endregion
}
