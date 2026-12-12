using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What a download's prompt asks: where its file goes, whether to keep a file
/// its engine warned about, or whether to go on with one the core judged
/// dangerous, which holds back the engine's destination request. Each question
/// takes the answers that fit it and rejects the rest.
internal sealed class EngineDownloadQuestion {
    #region Static Variables

    /// The question the platform's file chooser answers.
    public static readonly EngineDownloadQuestion Destination = new(asksAboutEngineWarning: false, answerApproval: Mismatched,
        answerDestination: (app, answer, prompt, changes) => {
            var engineDownloads = app.EngineDownloads;
            var download = prompt.Download;
            // A path that names no file on this device is refused before anything settles, so the
            // question keeps waiting, and the record it makes is ready before the prompt goes.
            SetDownloadDestination? destined = null;
            var requiresFilename = app.Device.Platform.Downloads.RequiresDestinationFilename;
            if (answer.Path is { } path && (path.Length > 0 || requiresFilename)) {
                if (EngineDownloads.LocalFileAddress(path, requiresFilename) is not { } address)
                    throw new Rejected(new InvalidDownloadDestination(answer.PromptId));
                if (download.IsLive) destined = new(download.DownloadId, address, System.IO.Path.GetFileName(path));
            }
            engineDownloads.Settle(answer.PromptId, changes);
            if (destined is not null) engineDownloads.Record(destined, changes);
            app.Issue(download.Engine, new SettleDownloadDestination(answer.PromptId, answer.Path));
        }, asksForDestination: true);
    public static readonly EngineDownloadQuestion Approval = new(asksAboutEngineWarning: true,
        answerApproval: (app, answer, prompt, changes) => {
            var engineDownloads = app.EngineDownloads;
            var download = prompt.Download;
            engineDownloads.Settle(answer.PromptId, changes);
            if (answer.Approved) {
                app.Issue(download.Engine, new ApproveEngineDownload(download.ProfileId, download.EngineId, download.ApprovalToken ?? ""));
            } else {
                app.Issue(download.Engine, new CancelEngineDownload(download.ProfileId, download.EngineId));
                engineDownloads.Record(new CancelDownload(download.DownloadId, EngineDownloads.CanceledMessage), changes);
                engineDownloads.End(download, changes);
            }
        }, answerDestination: Mismatched);
    public static readonly EngineDownloadQuestion Risk = new(asksAboutEngineWarning: false,
        answerApproval: (app, answer, prompt, changes) => {
            var engineDownloads = app.EngineDownloads;
            var download = prompt.Download;
            engineDownloads.Settle(answer.PromptId, changes);
            var held = prompt.Held!;
            if (answer.Approved && engineDownloads.SpaceOf(held.Download) is { } space) {
                download.ReasonsApproved = true;
                engineDownloads.AskDestination(download, held, space, changes);
            } else {
                app.Issue(download.Engine, new SettleDownloadDestination(held.PromptId, Path: null));
                engineDownloads.Record(new CancelDownload(download.DownloadId,
                    answer.Approved ? EngineDownloads.CanceledMessage : EngineDownloads.DeclinedMessage), changes);
                engineDownloads.End(download, changes);
            }
        }, answerDestination: Mismatched);

    public static IReadOnlyList<EngineDownloadQuestion> All { get; } = [Destination, Approval, Risk];

    #endregion

    #region Variables

    /// The prompt asks about a warning the engine raised, so it settles when
    /// the engine resolves that warning or raises another.
    public bool AsksAboutEngineWarning { get; }

    /// The platform's file chooser answers this question.
    public bool AsksForDestination { get; }

    private readonly Action<OhmApp, AnswerDownloadApproval, EngineDownloads.Waiting, ChangeFeed> answerApproval;
    private readonly Action<OhmApp, AnswerDownloadDestination, EngineDownloads.Waiting, ChangeFeed> answerDestination;

    #endregion

    #region Constructors

    private EngineDownloadQuestion(bool asksAboutEngineWarning,
        Action<OhmApp, AnswerDownloadApproval, EngineDownloads.Waiting, ChangeFeed> answerApproval,
        Action<OhmApp, AnswerDownloadDestination, EngineDownloads.Waiting, ChangeFeed> answerDestination,
        bool asksForDestination = false) {
        AsksAboutEngineWarning = asksAboutEngineWarning;
        AsksForDestination = asksForDestination;
        this.answerApproval = answerApproval;
        this.answerDestination = answerDestination;
    }

    #endregion

    #region Actions - Answers

    /// Whether the person keeps the file `prompt`, which asks this question, is about.
    public void Answer(OhmApp app, AnswerDownloadApproval answer, EngineDownloads.Waiting prompt, ChangeFeed changes) =>
        answerApproval(app, answer, prompt, changes);

    /// Where the file `prompt`, which asks this question, is about goes.
    public void Answer(OhmApp app, AnswerDownloadDestination answer, EngineDownloads.Waiting prompt, ChangeFeed changes) =>
        answerDestination(app, answer, prompt, changes);

    /// An answer to a question the prompt does not ask.
    private static void Mismatched(OhmApp app, PromptIntent answer, EngineDownloads.Waiting prompt, ChangeFeed changes) =>
        throw new Rejected(new PromptAnswerMismatch(answer.PromptId));

    #endregion
}
