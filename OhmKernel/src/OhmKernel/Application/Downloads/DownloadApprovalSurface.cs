using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// How a question about a dangerous download shows in its window, as the
/// Mac's `BrowserDialogPresenter.approveDownload` shows it: a warning headed
/// by the file's name, the core's reasons, the engine's warning, where the
/// file came from and its Space. Going on with a download the core judged
/// dangerous, before it has a place, leads with Download, the default, and
/// says what the system does with the finished file. Keeping a file its engine
/// warned about leads with Cancel, the default, so Return keeps nothing.
/// Cancel answers Escape in both.
internal sealed class DownloadApprovalSurface {
    #region Static Variables

    /// Whether to go on with a download the core judged dangerous.
    public static readonly DownloadApprovalSurface Proceeding = new(title: PromptLabel.DownloadQuestion, approve: PromptLabel.Download,
        approvesByDefault: true, notesMarking: true);

    /// Whether to keep a file its engine warned about.
    public static readonly DownloadApprovalSurface Keeping = new(title: PromptLabel.KeepQuestion, approve: PromptLabel.KeepDownload,
        approvesByDefault: false, notesMarking: false);

    #endregion

    #region Variables

    /// The heading, which names the file.
    private readonly PromptLabel title;

    /// The button that goes on with the download.
    private readonly PromptLabel approve;

    /// Whether the button that goes on is the default and comes first, rather
    /// than Cancel.
    private readonly bool approvesByDefault;

    /// Whether the question says what the system does with the finished file.
    private readonly bool notesMarking;

    #endregion

    #region Constructors

    private DownloadApprovalSurface(PromptLabel title, PromptLabel approve, bool approvesByDefault, bool notesMarking) {
        this.title = title;
        this.approve = approve;
        this.approvesByDefault = approvesByDefault;
        this.notesMarking = notesMarking;
    }

    #endregion

    #region Actions - Describing

    /// How the question `asked` asks shows in its window, for the Space and
    /// platform `context` names.
    public PromptSurface Surface(DownloadApprovalAsked asked, PromptContext context) {
        List<PromptText> paragraphs = [.. asked.Reasons.Select(reason => new PromptRiskReasonText(reason))];
        if (asked.Warning is { } warning) paragraphs.Add(new PromptWarningText(warning));
        paragraphs.Add(asked.SourceHost is { } host
            ? PromptLabel.DownloadSourceAndSpace.Pairing(PromptLiteral.Host.Text(host), context.Space)
            : PromptLabel.DownloadSpace.Naming(context.Space));
        if (notesMarking && context.Platform.Downloads.Marking is { } marking) paragraphs.Add(marking.Plain());
        var goesOn = new PromptAction(approve.Plain(), AccessibilityTitle: null, IsDestructive: false, IsDefault: approvesByDefault,
            AnswersEscape: false, context.Answering(new AnswerDownloadApproval(asked.PromptId, Approved: true)));
        var cancels = new PromptAction(PromptLabel.Cancel.Plain(), AccessibilityTitle: null, IsDestructive: false,
            IsDefault: !approvesByDefault, AnswersEscape: true, context.Answering(new AnswerDownloadApproval(asked.PromptId, Approved: false)));
        return new ButtonPrompt(new(title.Naming(PromptLiteral.Filename.Text(asked.Filename)), paragraphs,
            approvesByDefault ? [goesOn, cancels] : [cancels, goesOn], Warns: true));
    }

    #endregion
}
