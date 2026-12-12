using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// One isolated evaluation and the states it reports while running and when it settles.
public sealed record ReaderModeStep(ReaderModeState Pending, ReaderModeState Success,
    ReaderModeState Failure, string? FailureMessage = null);

/// The desktop Reader session's evaluations, as the shared BrowserReaderModeSession runs them.
public sealed record ReaderModeSteps(ReaderModeStep Probe, ReaderModeStep Show, ReaderModeStep Hide);

#endregion

/// Supplies Reader's shared extractor and renderer with the desktop host's document binding.
public sealed record ReaderModeBridge : StandaloneQuery<ReaderModeSteps> {
    #region Static Variables

    private const string ArticleUnavailable = "Reader Mode is not available for this page.";
    private const string PresentationFailed = "This page could not be presented in Reader Mode.";

    #endregion

    #region Actions - Answering

    internal override ReaderModeSteps Answer(StandaloneContext context) => new(
        new(ReaderModeState.Checking, ReaderModeState.Available, ReaderModeState.Unavailable),
        new(ReaderModeState.Activating, ReaderModeState.Active, ReaderModeState.Unavailable, ArticleUnavailable),
        new(ReaderModeState.Active, ReaderModeState.Available, ReaderModeState.Active, PresentationFailed));

    internal static string HostSource() {
        var source = ContentBridge.ReaderMode.Script(includeTestingHooks: false).Source;
        return $$"""
            const readerModeLabel = "Reader Mode";
            const readerModePrintLayout = true;
            const reader = (action) => {
            {{source}}
            };
            const readerDocument = globalThis.__ohmReaderDocument;
            const matchesDocument = readerDocument?.key === documentKey;

            if (operation === "probe") {
                // A live document can move between windows with Reader still open.
                const current = readerDocument ?? { key: documentKey, isActive: false };
                if (!readerDocument) {
                    globalThis.__ohmReaderDocument = current;
                    addEventListener("pagehide", () => {
                        reader("deactivate");
                        delete globalThis.__ohmReaderDocument;
                    }, { once: true });
                }
                return current.isActive || reader("availability") ? current : false;
            }
            if (!matchesDocument) return null;
            if (operation === "show") {
                if (!reader("activate")) return false;
                readerDocument.isActive = true;
                return readerDocument;
            }
            if (operation !== "hide" || !reader("deactivate")) return null;
            readerDocument.isActive = false;
            return reader("availability") ? readerDocument : false;
            """;
    }

    #endregion
}
