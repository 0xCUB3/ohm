namespace OhmKernel.Contracts;

/// The fixed words a browser window's caption controls, download feedback,
/// native-view fallback card, failed-page view, engine bars, tab status marks
/// and session recovery show and speak. Each member's `Text` matches the
/// Mac's String Catalog key verbatim where the Mac shows the same words. A
/// label travels as its index in `All`, so `All` is append-only.
public sealed class WindowChromeLabel {
    #region Static Variables

    /// Download completion notice with the finished file's name in slot zero.
    public static readonly WindowChromeLabel DownloadFinished = new(name: "downloadFinished", text: "Downloaded {0}");

    /// Opens the download named in a finished download notice.
    public static readonly WindowChromeLabel OpenFinishedDownload = new(name: "openFinishedDownload", text: "Open");

    /// The window caption button that minimizes the window.
    public static readonly WindowChromeLabel Minimize = new(name: "minimize", text: "Minimize");

    /// The window caption button that maximizes the window.
    public static readonly WindowChromeLabel Maximize = new(name: "maximize", text: "Maximize");

    /// What assistive technologies call the maximize button while the window is
    /// already maximized.
    public static readonly WindowChromeLabel Restore = new(name: "restore", text: "Restore");

    /// The tooltip of the maximize button while the window is already maximized.
    public static readonly WindowChromeLabel RestoreDown = new(name: "restoreDown", text: "Restore Down");

    /// The window caption button that closes the window.
    public static readonly WindowChromeLabel Close = new(name: "close", text: "Close");

    /// The notice shown and spoken when a download starts without a flight arc,
    /// as `BrowserMacDownloadFeedbackLayer` announces it.
    public static readonly WindowChromeLabel DownloadStarted = new(name: "downloadStarted", text: "Download started");

    /// The heading shown when a saved tab holds a native view this build does
    /// not know, as `BrowserNativeTabHost` displays it.
    public static readonly WindowChromeLabel UnsupportedNativeTabTitle = new(name: "unsupportedNativeTabTitle",
        text: "This tab needs a newer Ohm");

    /// The explanation shown beneath `UnsupportedNativeTabTitle`, as
    /// `BrowserNativeTabHost` displays it.
    public static readonly WindowChromeLabel UnsupportedNativeTabDescription = new(
        name: "unsupportedNativeTabDescription", text: "Its content is still saved. Update Ohm to open it.");

    /// The startup failure shown by the desktop interface when the core opens no workspace.
    public static readonly WindowChromeLabel WorkspaceNotOpened = new(name: "workspaceNotOpened",
        text: "The core opened no workspace.");

    /// The label for the address toolbar of an individual split card.
    public static readonly WindowChromeLabel SplitPageBar = new(name: "splitPageBar", text: "Page bar for %@");

    /// What assistive technologies call the floating preview of a hovered link,
    /// as `BrowserLinkHoverPreview` labels it.
    public static readonly WindowChromeLabel LinkDestination = new(name: "linkDestination", text: "Link destination");
    /// The failed page's button that loads its address again, as
    /// `BrowserNavigationFailureRetryButton` shows it, and what it says it does.
    public static readonly WindowChromeLabel TryAgain = new(name: "tryAgain", text: "Try Again");
    public static readonly WindowChromeLabel TryAgainHint = new(name: "tryAgainHint", text: "Retries the failed address");

    /// The failed page's button that returns to the page before, as
    /// `BrowserNavigationFailureBackButton` shows it, and what it says it does.
    public static readonly WindowChromeLabel GoBack = new(name: "goBack", text: "Go Back");
    public static readonly WindowChromeLabel GoBackHint = new(name: "goBackHint", text: "Returns to the last page");

    /// The failed page's button that shows and hides its technical details, as
    /// `BrowserNavigationFailureDetailsButton` names it each way.
    public static readonly WindowChromeLabel ShowFailureDetails = new(name: "showFailureDetails", text: "Details");
    public static readonly WindowChromeLabel HideFailureDetails = new(name: "hideFailureDetails", text: "Hide Details");

    /// The heading of the failed page's suggestions, as
    /// `BrowserNavigationFailureSuggestions` shows it.
    public static readonly WindowChromeLabel FailureSuggestions = new(name: "failureSuggestions", text: "Try this");

    /// What assistive technologies call the failed page's error code.
    public static readonly WindowChromeLabel FailureErrorCode = new(name: "failureErrorCode", text: "Error code");

    /// What a failed page's message calls a site whose address names no host,
    /// as `PageFailure.displayHost` does.
    public static readonly WindowChromeLabel FailingSite = new(name: "failingSite", text: "this site");

    /// The failed page's technical details and the rows they list, as
    /// `BrowserNavigationFailureTechnicalDetails` shows them.
    public static readonly WindowChromeLabel TechnicalDetails = new(name: "technicalDetails", text: "Technical Details");
    public static readonly WindowChromeLabel FailureAddress = new(name: "failureAddress", text: "Address");
    public static readonly WindowChromeLabel FailureErrorDomain = new(name: "failureErrorDomain", text: "Error Domain");
    public static readonly WindowChromeLabel FailureErrorNumber = new(name: "failureErrorNumber", text: "Error Number");
    public static readonly WindowChromeLabel FailureLoadingStage = new(name: "failureLoadingStage", text: "Loading Stage");
    public static readonly WindowChromeLabel FailedBeforeContent = new(name: "failedBeforeContent",
        text: "Before content loaded");
    public static readonly WindowChromeLabel FailedAfterContent = new(name: "failedAfterContent",
        text: "After content started loading");

    /// What an engine bar's minimize button says it does, as
    /// `BrowserEngineInfoBarStack` shows it.
    public static readonly WindowChromeLabel HideInfoBarHint = new(name: "hideInfoBarHint",
        text: "Hide until you come back to this tab");

    /// What an engine bar's close button is called.
    public static readonly WindowChromeLabel DismissInfoBar = new(name: "dismissInfoBar", text: "Dismiss");

    /// What a launch whose core couldn't open the session shows, as
    /// `BrowserSessionRecoveryView` says it, less iCloud, which Windows doesn't
    /// sync with.
    public static readonly WindowChromeLabel SessionNotOpened = new(name: "sessionNotOpened",
        text: "Ohm couldn't open your session");
    public static readonly WindowChromeLabel SessionFilesPreserved = new(name: "sessionFilesPreserved",
        text: "Your saved files are preserved. Browsing will stay stopped until your session can be opened.");
    public static readonly WindowChromeLabel SessionFromNewerApp = new(name: "sessionFromNewerApp",
        text: "This session was saved by a newer version of Ohm. Update Ohm before opening it.");
    public static readonly WindowChromeLabel RecoveryCheckpointAvailable = new(name: "recoveryCheckpointAvailable",
        text: "A recovery checkpoint is available from %@.");
    public static readonly WindowChromeLabel NoRecoveryCheckpoint = new(name: "noRecoveryCheckpoint",
        text: "No recovery checkpoint is available. Retry after checking that your disk is available and has free space.");
    public static readonly WindowChromeLabel RestoreCheckpoint = new(name: "restoreCheckpoint", text: "Restore Checkpoint");
    public static readonly WindowChromeLabel RetrySession = new(name: "retrySession", text: "Retry");
    public static readonly WindowChromeLabel ShowSavedFiles = new(name: "showSavedFiles", text: "Show Saved Files");
    public static readonly WindowChromeLabel RestoreCheckpointQuestion = new(name: "restoreCheckpointQuestion",
        text: "Restore the last checkpoint?");
    public static readonly WindowChromeLabel RestoreCheckpointWarning = new(name: "restoreCheckpointWarning",
        text: "Changes made after this checkpoint may be missing. Ohm will keep a separate copy of the current files.");
    public static readonly WindowChromeLabel CheckpointNotRestored = new(name: "checkpointNotRestored",
        text: "Ohm couldn’t restore the checkpoint.");

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<WindowChromeLabel> All { get; } = [
        Minimize, Maximize, Restore, RestoreDown, Close, DownloadStarted, UnsupportedNativeTabTitle,
        UnsupportedNativeTabDescription, WorkspaceNotOpened, SplitPageBar, LinkDestination, TryAgain, TryAgainHint,
        GoBack, GoBackHint, ShowFailureDetails, HideFailureDetails, FailureSuggestions, FailureErrorCode,
        TechnicalDetails, FailureAddress, FailureErrorDomain, FailureErrorNumber, FailureLoadingStage,
        FailedBeforeContent, FailedAfterContent, HideInfoBarHint, DismissInfoBar, SessionNotOpened,
        SessionFilesPreserved, SessionFromNewerApp, RecoveryCheckpointAvailable, NoRecoveryCheckpoint,
        RestoreCheckpoint, RetrySession, ShowSavedFiles, RestoreCheckpointQuestion, RestoreCheckpointWarning,
        CheckpointNotRestored, FailingSite, DownloadFinished, OpenFinishedDownload
    ];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private WindowChromeLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static WindowChromeLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
