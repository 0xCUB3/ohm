using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

#region Types

/// The current state required to commit a palette pick.
/// `App`: The app receiving the pick.
/// `Changes`: The turn's change feed.
/// `Workspace`: The workspace owning the origin.
/// `Space`: The validated origin Space.
internal sealed record PaletteCommitContext(OhmApp App, ChangeFeed Changes, NativeSessionAuthority Workspace, SpaceState Space);

#endregion

internal sealed partial class Device {
    #region Actions - Palette source

    /// Resolves the window and Space that own a pick, even after a host command removed its source.
    internal (Window Window, NativeSessionAuthority Workspace, SpaceState Space) PaletteSpace(
        PaletteOrigin origin, bool allowsLocked, bool allowsStandIn = false) {
        bool standIn = origin.Surface.UsesRememberedTabAsStandIn;
        if (standIn && !allowsStandIn) throw new Rejected(new PaletteSourceChanged(origin.WindowId));
        var window = Opened(origin.WindowId);
        var workspace = Workspace(window.WorkspaceId);
        var space = Available(workspace.Current, origin.SpaceId) ?? throw new Rejected(new UnknownSpace(origin.SpaceId));
        if ((!allowsLocked || standIn) && workspace.IsLocked(space)) throw new Rejected(new SpaceLocked(space.Id));
        return (window, workspace, space);
    }

    /// Resolves a source with the window that owns it and checks the named tab and page.
    internal (Window Window, NativeSessionAuthority Workspace, SpaceState Space) PaletteSource(PaletteOrigin origin, Pages pages,
        bool followsWindow, bool allowsLocked, bool allowsStandIn = false) {
        var (window, workspace, space) = PaletteSpace(origin, allowsLocked, allowsStandIn);
        var state = workspace.Current;
        if (origin.Surface.UsesRememberedTabAsStandIn
            && (workspace.Kind.IsPrivate || origin.TabId is null || window.Tab(space.Id) != origin.TabId))
            throw new Rejected(new PaletteSourceChanged(origin.WindowId));
        if (followsWindow && origin.Surface.FollowsWindow && (window.ShownSpaceId != space.Id
            || (origin.TabId is { } shown ? !window.OnScreen(state).Contains(shown) : window.Tab(space.Id) is not null)))
            throw new Rejected(new PaletteSourceChanged(origin.WindowId));
        if (origin.TabId is { } tab && !space.Tabs.Any(candidate => candidate.Id == tab))
            throw new Rejected(new UnknownTab(tab));
        if (origin.Surface.RequiresStartPage && (origin.TabId is { } embedded
            ? !space.Tabs.Any(candidate => candidate.Id == embedded && candidate.IsStartPage)
            : window.ShownSpaceId != space.Id || window.Tab(space.Id) is not null))
            throw new Rejected(new PaletteSourceChanged(origin.WindowId));
        if (origin.Surface.OpensNatively) {
            if (origin.TabId is not null) throw new Rejected(new PaletteSourceChanged(origin.WindowId));
            if (origin.PageId is { } transient) workspace.RequirePendingTransient(transient);
        }
        if (origin.PageId is { } pageId && (pages.Hosted(pageId) is not { Phase.HoldsEnginePage: true } page
            || page.WorkspaceId != workspace.WorkspaceId
            || page.SpaceId != space.Id || page.TabId != origin.TabId || page.WindowId != origin.WindowId))
            throw new Rejected(new PaletteSourceChanged(origin.WindowId));
        return (window, workspace, space);
    }

    /// Resolves a standalone Quick Window's live page for ranking without opening a browser window.
    internal (Window? Window, NativeSessionAuthority Workspace, SpaceState Space) PaletteRankingSource(
        PaletteOrigin origin, Pages pages) {
        if (origin.Surface.OpensNatively && origin.TabId is null && origin.PageId is { } pageId
            && pages.Hosted(pageId) is { IsStandaloneQuickWindow: true, Phase.HoldsEnginePage: true, TabId: null } page
            && page.WindowId == origin.WindowId && page.SpaceId == origin.SpaceId) {
            var workspace = Workspace(page.WorkspaceId);
            var space = pages.Browsing(page);
            workspace.RequirePendingTransient(pageId);
            return (null, workspace, space);
        }
        return PaletteSource(origin, pages, followsWindow: true, allowsLocked: true, allowsStandIn: true);
    }

    /// Captures an immutable palette question's Space, tab exclusion, preferences and memory.
    internal Palette CapturePalette(NativeSessionAuthority workspace, Guid spaceId, Guid? excludedTab, bool allowsInternalPages,
        DateTimeOffset now, bool searchesCommandTerms = false) {
        var session = workspace.Current;
        var space = Available(session, spaceId);
        if (space is not null && workspace.IsLocked(space)) space = null;
        var others = session.Spaces.Where(other => other.Id != spaceId && Available(session, other.Id) is not null).ToList();
        var preferences = PersistentPreferences() ?? session.AppPreferences ?? AppPreferences.Default;
        var memory = MemoryOf(space is null ? spaceId : session.RecordsOwner(space).Id);
        return new(space is null ? null : session.Searched(space), excludedTab, workspace.Kind.IsPrivate, allowsInternalPages,
            preferences, SearchCatalog, memory, others, now) { SearchesCommandTerms = searchesCommandTerms };
    }

    #endregion
}
