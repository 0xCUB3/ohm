using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// How each kind of script dialog shows in its window, as the Mac's
/// `BrowserDialogPresenter` shows it: an alert with OK, a confirmation with OK
/// and Cancel, a question that takes text in a field with OK and Cancel, and
/// the question whether to leave a page, which names the page's server rather
/// than repeating what the page wrote. The engine contract fixes
/// `JavaScriptDialogKind`'s spelling, so what each kind shows is declared
/// here, and `Of` reads it.
internal sealed class ScriptDialogSurface {
    #region Static Variables

    /// `presentAlert`: OK answers the alert, from Return or Escape alike.
    public static readonly ScriptDialogSurface Alert = new(JavaScriptDialogKind.Alert, asksToLeavePage: false,
        describe: (question, context) => new ButtonPrompt(new(SourceTitle(question, context), Message(question), [
            Accepting(PromptLabel.Okay, context, isDefault: true, answersEscape: true)
        ], Warns: false)));

    /// `presentConfirm`: OK accepts and is the default, Cancel declines and
    /// answers Escape.
    public static readonly ScriptDialogSurface Confirm = new(JavaScriptDialogKind.Confirm, asksToLeavePage: false,
        describe: (question, context) => new ButtonPrompt(new(SourceTitle(question, context), Message(question), [
            Accepting(PromptLabel.Okay, context, isDefault: true, answersEscape: false),
            Declining(PromptLabel.Cancel, context)
        ], Warns: false)));

    /// `presentPrompt`: OK sends the field's text and is the default, Cancel
    /// declines and answers Escape. The field starts with the page's text.
    public static readonly ScriptDialogSurface Prompt = new(JavaScriptDialogKind.Prompt, asksToLeavePage: false,
        describe: (question, context) => new ScriptTextPrompt(new(SourceTitle(question, context), Message(question), [
            new(PromptLabel.Okay.Plain(), AccessibilityTitle: null, IsDestructive: false, IsDefault: true, AnswersEscape: false,
                new PromptSubmitTextMove(context.Owner.WindowId, context.PromptId)),
            Declining(PromptLabel.Cancel, context)
        ], Warns: false), PromptLiteral.FieldText.Shown(question.DefaultText)));

    /// `presentBeforeUnload`: a warning that names the page's server; Leave
    /// Page leaves and is the default, Stay on Page keeps the page and
    /// answers Escape.
    public static readonly ScriptDialogSurface BeforeUnload = new(JavaScriptDialogKind.BeforeUnload, asksToLeavePage: true,
        describe: (question, context) => new ButtonPrompt(new(PromptLabel.LeavePageQuestion.Plain(),
            [PromptLabel.UnsavedChanges.Naming(Source(question, context))], [
                Accepting(PromptLabel.LeavePage, context, isDefault: true, answersEscape: false),
                Declining(PromptLabel.StayOnPage, context)
            ], Warns: true)));

    /// Every kind's surface.
    public static IReadOnlyList<ScriptDialogSurface> All { get; } = [Alert, Confirm, Prompt, BeforeUnload];

    #endregion

    #region Variables

    /// The kind of dialog the engine reports.
    public JavaScriptDialogKind Kind { get; }

    /// Whether this dialog can answer an explicit check before the page closes.
    public bool AsksToLeavePage { get; }

    /// How a dialog of the kind shows in its window.
    private readonly Func<ScriptDialogQuestion, PromptContext, PromptSurface> describe;

    #endregion

    #region Constructors

    private ScriptDialogSurface(JavaScriptDialogKind kind, bool asksToLeavePage,
        Func<ScriptDialogQuestion, PromptContext, PromptSurface> describe) {
        Kind = kind;
        AsksToLeavePage = asksToLeavePage;
        this.describe = describe;
    }

    #endregion

    #region Actions - Lookup

    /// What the engine's `kind` of dialog shows.
    public static ScriptDialogSurface Of(JavaScriptDialogKind kind) => All.First(surface => surface.Kind == kind);

    #endregion

    #region Actions - Describing

    /// How `question`, asked as `context` says, shows in its window.
    public PromptSurface Surface(ScriptDialogQuestion question, PromptContext context) => describe(question, context);

    /// A button that accepts the dialog.
    private static PromptAction Accepting(PromptLabel title, PromptContext context, bool isDefault, bool answersEscape) =>
        new(title.Plain(), AccessibilityTitle: null, IsDestructive: false, isDefault, answersEscape,
            context.Answering(new AnswerScriptDialog(context.PromptId, Accepted: true, Text: null)));

    /// A button that declines the dialog and answers Escape.
    private static PromptAction Declining(PromptLabel title, PromptContext context) =>
        new(title.Plain(), AccessibilityTitle: null, IsDestructive: false, IsDefault: false, AnswersEscape: true,
            context.Answering(new AnswerScriptDialog(context.PromptId, Accepted: false, Text: null)));

    /// The heading that names the server whose document opened the dialog.
    private static PromptText SourceTitle(ScriptDialogQuestion question, PromptContext context) =>
        PromptLabel.ScriptSource.Naming(Source(question, context));

    /// The page's message, where it wrote one.
    private static IReadOnlyList<PromptText> Message(ScriptDialogQuestion question) =>
        question.Message.Length > 0 ? [PromptLiteral.Message.Text(question.Message)] : [];

    /// The server whose document opened the dialog, as
    /// `BrowserDialogPresenter.sourceLabel` names it: the document's address,
    /// or the page's when the engine gave none that parses, by its host, with
    /// the port only when it is not the scheme's default; Ohm itself for an
    /// address with no host.
    private static PromptText Source(ScriptDialogQuestion question, PromptContext context) {
        if (!Uri.TryCreate(question.SourceUrl, UriKind.Absolute, out var address)
            && !Uri.TryCreate(context.Address, UriKind.Absolute, out address))
            return PromptLabel.Product.Plain();
        if (address.Host.Length > 0 && address.IsDefaultPort) return PromptLiteral.Host.Text(address.Host);
        return new AuthenticationSource(address.Host, address.Port, address.Scheme).Shown();
    }

    #endregion
}
