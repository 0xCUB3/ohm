using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// The pages whose videos may float, in the departing window's order of focus.
public sealed record PictureInPictureCandidates(IReadOnlyList<Guid> PageIds, bool IncludesMuted);

#endregion

/// Which pages that left this window may float a playing video. A tab that
/// another window still shows, a locked Space, and a site the person blocked
/// cannot enter automatically. The engine chooses whether it has a video.
public sealed record PictureInPictureOnTabDeparture(Guid WindowId, IReadOnlyList<Guid> PageIds)
    : Query<PictureInPictureCandidates> {
    #region Actions - Answering

    internal override PictureInPictureCandidates Answer(OhmApp app) {
        var pages = app.Pages;
        var device = pages.Device;
        if (!device.Platform.Pages.SupportsAutomaticPictureInPicture || device.OpenWindow(WindowId) is not { } window
            || device.Attached(window.WorkspaceId) is not { } workspace)
            return new([], false);

        var preferences = workspace.Preferences(workspace.Current);
        if (!preferences.AutomaticallyEntersPictureInPicture) return new([], false);

        var shown = device.OnScreenTabs(window.WorkspaceId);
        return new([.. PageIds.Distinct().Where(id => pages.Hosted(id) is { Phase: var phase, TabId: { } tab, WindowId: var owner } page
            && phase == PagePhase.Live && owner == WindowId && page.WorkspaceId == window.WorkspaceId
            && !shown.Contains(tab) && pages.Tab(page) is not null && pages.Shown(page) is not null
            && (page.SiteControlOrigin is not { } origin || !device.Answer(new SiteDecision(
                page.SpaceId, origin, SitePermission.AutomaticPictureInPicture, Detail: null)).Decision.Denies))],
            preferences.FloatsMutedVideo);
    }

    #endregion
}
