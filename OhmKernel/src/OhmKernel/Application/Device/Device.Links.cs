using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// This device's link preferences, which the device store keeps and never
/// syncs, and where a link another app hands a window opens under them.
internal sealed partial class Device {
    #region Variables

    private LinkPreferences links = LinkPreferences.Default;
    internal LinkPreferences Links { get => links; set => links = value; }

    /// Whether a window follows a tab it moves to another Space, as this
    /// device's link preferences say. A session's intent reads it holding
    /// the session's gate, which comes before the device lock.
    internal bool FollowsMovedTabs {
        get {
            lock (gate) return links.FollowsMovedTabs;
        }
    }

    #endregion

    #region Actions - Link intents

    /// Runs one link intent, publishing the preferences when they changed.
    public void Handle(LinkIntent intent, DeviceTurn turn) => intent.Apply(this, turn);

    /// Keeps the preferences `revise` makes of the device's own, and publishes
    /// them when they changed.
    internal void ReviseLinks(ChangeFeed changes, Func<LinkPreferences, LinkPreferences> revise) {
        lock (gate) Revise(revise(links), changes);
    }

    /// Forgets a deleted Space in the link preferences: its routes, its
    /// choice as the external-link Space and the sites that remembered it.
    public void ForgetLinks(Guid spaceId, ChangeFeed changes, bool enqueue = true) {
        ArgumentNullException.ThrowIfNull(changes);
        lock (gate) Revise(links.Forgetting(spaceId), changes, enqueue);
    }

    /// Keeps `revised` and publishes it when it differs from the preferences
    /// the device holds. The caller holds the device lock.
    private void Revise(LinkPreferences revised, ChangeFeed changes, bool enqueue = true) {
        if (revised.Equals(links)) return;
        links = revised;
        if (enqueue) storage?.EnqueueDevice(Records());
        changes.Publish(new LinkPreferencesChanged(links));
    }

    #endregion

    #region Actions - Routing

    /// What following a link from a page does: a page for a tab reads the
    /// tab's place and saved address, a Peek brings the tabs it opens to the
    /// front, and the rest follows this device's link preferences.
    public LinkNavigationAnswer Answer(LinkNavigation question, Pages pages) {
        ArgumentNullException.ThrowIfNull(question);
        ArgumentNullException.ThrowIfNull(pages);
        LinkPreferences preferences;
        lock (gate) preferences = links;
        var gesture = question.Gesture;
        var (peek, newTab) = preferences.PeekModifier.Intent(gesture.Modifiers, gesture.MiddleClick);
        var page = pages.Hosted(question.PageId);
        var tab = page is { TabId: { } tabId }
            ? Attached(page.WorkspaceId)?.Current.ViewedSpace(page.SpaceId)?.Tabs
                .FirstOrDefault(candidate => candidate.Id == tabId)
            : null;
        bool focuses = preferences.FocusesNewTabs || page is { TabId: null, Transient.OpensNewTabsInFront: true };
        var decision = LinkNavigationDecision.For(question.Url, gesture.UserActivated, gesture.TopLevel, peek, newTab,
            gesture.Modifiers.HasFlag(ShortcutModifiers.Shift), focuses, hasContext: tab is not null, tab?.Placement,
            tab?.SavedAddress, preferences.OpensPeekAutomatically);
        // Only Chromium's click handling verifies input for a cross-Space navigation.
        if (question.VerifiedLinkClick && decision != LinkNavigationDecision.PeekModifier && gesture.UserActivated && gesture.TopLevel
            && question.Url is { } url && page is not null && page.Engine.Kind == EngineKind.Chromium
            && InternalLinkDestination(page, url) is { } destination)
            return new(decision == LinkNavigationDecision.BackgroundTab
                ? LinkNavigationDecision.RouteToBackgroundSpace : LinkNavigationDecision.RouteToSpace,
                new InternalLinkRoute(page.WindowId, page.SpaceId, destination));
        return new(decision);
    }

    /// Where a click in a window's live Space routes, if an opted-in rule applies.
    internal Guid? InternalLinkDestination(Page page, string url) =>
        page.Phase.HoldsEnginePage && Showing(page.WindowId, null) is { } source && source.WorkspaceId == page.WorkspaceId
        && source.SpaceId == page.SpaceId
        && Attached(page.WorkspaceId) is { } workspace ? InternalLinkDestination(workspace, page.SpaceId, url) : null;

    /// Matches routes within the source's workspace. An internal route cannot open or unlock another workspace.
    internal Guid? InternalLinkDestination(NativeSessionAuthority workspace, Guid sourceSpaceId, string url) {
        if (workspace.Kind != WorkspaceKind.Persistent) return null;
        var session = workspace.Current;
        bool IsAvailable(Guid id) => Available(session, id) is { } space && !workspace.IsLocked(space);
        if (!IsAvailable(sourceSpaceId)) return null;
        LinkPreferences preferences;
        lock (gate) preferences = links;
        var destination = preferences.RouteInternal(url, id => Available(session, id) is { } space && !workspace.IsLocked(space)
            && (id == sourceSpaceId || space.Tabs.Count < BrowserTabCollection.MaximumTabs));
        return destination != sourceSpaceId ? destination : null;
    }

    /// Opens an internal route as a fresh navigation in the destination Space's browsing profile.
    internal static void OpenRoutedLink(OhmApp app, ChangeFeed changes, Guid workspaceId, Guid windowId, Guid spaceId, Guid tabId,
        string url, bool foreground) => new OpenTab(workspaceId, windowId, spaceId, tabId, new TabContent(url, View: null, Title: null),
            TabPlacement.Current, AfterTabId: null, Shows: foreground, PlacesAsNewTab: true).Commit(app, changes);

    #endregion
}
