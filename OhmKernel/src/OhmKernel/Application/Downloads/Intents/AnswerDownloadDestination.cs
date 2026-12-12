using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Where the file of a download goes, as the platform resolved it or the person
/// chose it, or none to cancel the download. It describes itself without the
/// path.
public sealed record AnswerDownloadDestination(Guid PromptId, [property: Sensitive] string? Path) : PromptIntent(PromptId) {
    #region Actions - Downloads

    /// A file going somewhere names the record's file.
    internal override void Apply(OhmApp app, ChangeFeed changes) {
        var prompt = app.EngineDownloads.Prompt(PromptId);
        prompt.Question.Answer(app, this, prompt, changes);
    }

    #endregion

    #region Actions - Description

    public override string ToString() => $"AnswerDownloadDestination {{ PromptId = {PromptId}, Path = <redacted> }}";

    #endregion
}
