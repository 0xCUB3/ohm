using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The person answered, in the window `WindowId`, the question `Answer`
/// answers, as a question that window's `WindowPromptQueue` lists says to.
/// The core runs `Answer` while that window lists the question, or for a
/// destination question it owns on a platform that accepts chooser replies
/// across Spaces. Whether to quit with downloads in progress is the device's
/// question, which any of its open windows answers. The core refuses other
/// waiting questions with `PromptNotInWindow`, questions that no longer wait
/// with `UnknownPrompt`, and closed windows with `WindowNotOpen`. A refusal
/// names only the prompt and the window.
public sealed record AnswerWindowPrompt(Guid WindowId, PromptIntent Answer) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => {
        var window = PromptWindow.Of(app, WindowId);
        if (!CanAnswer(app, window))
            throw new Rejected(new PromptNotInWindow(Answer.PromptId, WindowId));
        Answer.Apply(app, changes);
    });

    /// Whether `window` may answer the waiting question. A destination's
    /// chooser can finish after the owning window shows another Space.
    private bool CanAnswer(OhmApp app, PromptWindow window) {
        if (app.ClosePreparations.QuitPromptId == Answer.PromptId) return true;
        if (app.Prompts.WaitingPrompts.TryGetValue(Answer.PromptId, out var asked))
            return window.Lists(asked);
        var prompt = app.EngineDownloads.Prompt(Answer.PromptId);
        if (prompt.Download.Owner is not { } owner) return false;
        return prompt.Question.AsksForDestination && app.Device.Platform.Downloads.AnswersDestinationsAcrossSpaces
            ? window.Owns(owner) : window.Lists(owner);
    }

    #endregion
}
