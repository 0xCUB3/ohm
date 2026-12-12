using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The questions waiting on the person in the window `WindowId`, oldest
/// first, each with the window, Space and page it belongs to and how it is
/// shown, and the extension installs the window reviews, in the order they
/// began with waiting consent first on Windows. A page's question belongs to
/// the window and Space its page lived
/// in when it asked, and is listed while the window shows that page or
/// the page is asking to stay open during a close preparation. A download's
/// question belongs to the window and Space it began in, even after its page goes;
/// an extension review's, and its consent's, to the window and Space it began
/// in. Nothing listed holds what the person types or chose. Refused with
/// `WindowNotOpen` for a window that is not open. It is another reading of
/// the questions `ScriptDialogAsked`, `AuthenticationAsked`,
/// `PermissionAsked`, `DownloadApprovalAsked`, `DownloadDestinationAsked` and
/// `ExtensionInstallAsked` ask, which go on as they did.
[RefreshedBy(
    typeof(ScriptDialogAsked),
    typeof(AuthenticationAsked),
    typeof(PermissionAsked),
    typeof(DownloadApprovalAsked),
    typeof(DownloadDestinationAsked),
    typeof(PromptSettled),
    typeof(ClosePageAsked),
    typeof(CloseReady),
    typeof(DownloadPreferencesChanged),
    typeof(ExtensionInstallChanged),
    typeof(InstalledExtensionsChanged),
    typeof(PageChanged),
    typeof(WindowChanged),
    typeof(WindowClosed),
    typeof(SpaceSettingsChanged),
    typeof(SpaceLockChanged),
    typeof(SpacesChanged),
    typeof(WorkspaceChanged))]
public sealed record WindowPromptQueue(Guid WindowId) : Query<WindowPromptAnswer> {
    #region Actions - Answering

    internal override WindowPromptAnswer Answer(OhmApp app) {
        var window = PromptWindow.Of(app, WindowId);
        return new([.. app.Prompts.Routed(window).Concat(app.EngineDownloads.Routed(window))
                .OrderBy(routed => routed.Arrival).Select(routed => routed.Prompt)],
            [.. app.Extensions.Reviews(window)]);
    }

    #endregion
}
