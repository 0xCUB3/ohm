using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The continuous spelling preference the host applies when the app starts.
/// The stored session supplies it even when the app opens directly to a
/// private window, before any regular browsing workspace attaches.
public sealed record PageSpellingAtLaunch() : Query<bool> {
    #region Actions - Answering

    internal override bool Answer(OhmApp app) =>
        app.StoredSession?.Current.AppPreferences?.ChecksSpelling ?? AppPreferences.Default.ChecksSpelling;

    #endregion
}
