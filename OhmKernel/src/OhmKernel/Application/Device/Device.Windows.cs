using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

internal sealed partial class Device {
    #region Actions - Intents

    /// Runs one window intent, publishing what it changed to the turn's changes.
    public void Handle(WindowIntent intent, DeviceTurn turn) => intent.Apply(this, turn);

    internal static void Publish(IEnumerable<Change> published, ChangeFeed changes) {
        foreach (var change in published) changes.Publish(change);
    }

    /// Keeps the affected cards selected while their explicitly unloaded pages go.
    internal void HoldUnloaded(Guid workspaceId, SpaceState space, IReadOnlySet<Guid> tabIds, ChangeFeed changes) {
        var session = Workspace(workspaceId).Current;
        lock (gate)
            Publish(Changing(open.Values.Where(window => window.WorkspaceId == workspaceId),
                window => window.HoldUnloaded(space, tabIds), session), changes);
    }

    #endregion

    #region Actions - Queries

    /// The rule that would refuse `intent` in `authority` now, or null when it
    /// would be accepted. The identities a check draws are never used.
    internal static Rejection? Refusal(NativeSessionAuthority authority, SessionIntent intent, DateTimeOffset now, Pages pages) {
        try {
            authority.Check(intent, now, new SystemIdSource(), pages);
            return null;
        } catch (Rejected refused) {
            return refused.Rejection;
        }
    }

    /// The rule that would refuse `intent` in `authority` on `basis` at `now`,
    /// or null when it would be accepted. The identities a check draws are
    /// never used.
    internal static Rejection? Refusal(NativeSessionAuthority authority, SessionState basis, SessionIntent intent,
        DateTimeOffset now, Pages pages) {
        try {
            authority.Check(basis, intent, now, new SystemIdSource(), pages);
            return null;
        } catch (Rejected refused) {
            return refused.Rejection;
        }
    }

    /// Prepares one sidebar lift on a single captured session basis: previews
    /// the picks, releases pinned tabs mixed with other picks in sidebar order,
    /// refuses a pressed released pin with `PinnedTabsDragAlone`, and otherwise
    /// discovers the drop targets for the surviving selection.
    internal PreparedSidebarLift PrepareLift(PrepareSidebarLift request, Pages pages) {
        ArgumentNullException.ThrowIfNull(request);
        ArgumentNullException.ThrowIfNull(pages);
        var window = Opened(request.WindowId);
        var authority = Workspace(request.WorkspaceId);
        SessionState basis;
        SpaceState space;
        try {
            lock (NativeSessionAuthority.Gate) {
                basis = authority.IntentBasis();
                if (authority.IssuingWindow(request.WindowId)?.ShownSpaceId != request.SpaceId)
                    throw new Rejected(new SelectionChanged());
                space = authority.Editable(basis, request.SpaceId);
            }
        } catch (Rejected refused) {
            SelectedTabs empty = new(new([], [], []), [], [], []);
            return new(empty, [], new(refused.Rejection, [], [], Split: null, []));
        }
        var initial = SelectionPreview.Answer(space, request.TabIds, request.FolderIds);
        Guid[] pins = [.. initial.Members.Where(member => member.Placement == TabPlacement.Pinned).Select(member => member.Id)];
        if (pins.Length == 0 || (pins.Length == initial.Members.Count && initial.FolderIds.Count == 0)) {
            return new(initial, [], DropTargets.Discover(this, window, authority, basis, request.WorkspaceId,
                request.WindowId, request.SpaceId, initial.Selection, clock.Now, pages));
        }
        var released = pins.ToHashSet();
        Guid[] remainingTabs = [.. request.TabIds.Where(id => !released.Contains(id))];
        var filtered = SelectionPreview.Answer(space, remainingTabs, request.FolderIds);
        if (released.Contains(request.PressedRowId))
            return new(filtered, pins, new(new PinnedTabsDragAlone(), [], [], Split: null, []));
        return new(filtered, pins, DropTargets.Discover(this, window, authority, basis, request.WorkspaceId,
            request.WindowId, request.SpaceId, filtered.Selection, clock.Now, pages));
    }

    #endregion

    #region Actions - Lookup

    /// The open window, or `WindowNotOpen`.
    internal Window Opened(Guid windowId) {
        lock (gate) return open.TryGetValue(windowId, out var window) ? window : throw new Rejected(new WindowNotOpen(windowId));
    }

    /// The open window `windowId` names, or null when no such window is open.
    internal Window? OpenWindow(Guid windowId) {
        lock (gate) return open.GetValueOrDefault(windowId);
    }

    /// What `window` switches between in `space` (see `Window.RecentItems`):
    /// the shown item and the others whose pages `pages` holds loaded or that
    /// show a native view, which has nothing to load. While
    /// it has listed no other tab there, as after a launch or in a new window,
    /// the Space's loaded tab used last stands second, a split as one item,
    /// unless another open window shows it. A Space with Sub-Spaces lists the
    /// loaded tabs of its whole group instead (see `Window.GroupRecentItems`),
    /// leaving out its locked Spaces. A locked Space lists nothing, as its
    /// palette offers none of its tabs. Called without the device lock, since
    /// it reads whether the Space is locked.
    internal IReadOnlyList<RecentTabItem> RecentItems(Window window, SpaceState space, Pages pages) {
        var workspace = Workspace(window.WorkspaceId);
        if (workspace.IsLocked(space)) return [];
        var session = workspace.Current;
        IReadOnlyList<SpaceState> group = session.GroupOf(space.Id) is { SubSpaces.Count: > 0 } members
            ? [.. members.Members.Select(member => member.Id == space.Id ? space : Available(session, member.Id))
                .OfType<SpaceState>().Where(member => member.Id == space.Id || !workspace.IsLocked(member))]
            : [space];
        HashSet<Guid> loaded = [.. pages.LoadedTabs(window.WorkspaceId),
            .. group.SelectMany(member => member.Tabs).Where(tab => tab.NativeContent is not null).Select(tab => tab.Id)];
        lock (gate) {
            if (group.Count > 1) return window.GroupRecentItems(space, group, loaded);
            var items = window.RecentItems(space, loaded);
            if (items.Count != 1) return items;
            HashSet<Guid> elsewhere = [.. open.Values.Where(other => other.Id != window.Id)
                .Select(other => other.Tab(space.Id)).OfType<Guid>()];
            return window.LastUsed(space, elsewhere, loaded) is { } last ? [items[0], last] : items;
        }
    }

    /// The tab Close Tab closes in `window`: the one it shows, or with none
    /// shown, the first open tab of its unlocked Space that no window shows.
    /// Closing a tab never loads another, so a window can show none while tabs
    /// stay open, and closing it then would bring them back once it reopens.
    /// Null when only the window is left to close. Called without the device
    /// lock, since it reads whether the Space is locked.
    internal TabState? TabToClose(Window window) {
        var workspace = Workspace(window.WorkspaceId);
        var session = workspace.Current;
        Guid spaceId;
        Guid? shown;
        lock (gate) (spaceId, shown) = (window.ShownSpaceId, window.Tab(window.ShownSpaceId));
        if (Available(session, spaceId) is not { } space) return null;
        var tab = space.Tabs.FirstOrDefault(candidate => candidate.Id == shown);
        if (tab is null && !workspace.IsLocked(space)) {
            var onScreen = OnScreen(window.WorkspaceId, session);
            tab = space.Tabs.FirstOrDefault(open => open.Placement == TabPlacement.Current && !open.IsStartPage && !onScreen.Contains(open.Id));
        }
        return tab is null || TabDismissalAction.Of(tab.Placement, tab.IsStartPage, space.Tabs.Count).ClosesWindow ? null : tab;
    }

    /// Where the open window stands in `spaceId`, or in the Space it shows
    /// when that is null: its workspace, that Space, and the tab it shows
    /// there, if any. Null for a window that is not open.
    internal (Guid WorkspaceId, Guid SpaceId, Guid? TabId)? Showing(Guid windowId, Guid? spaceId) {
        lock (gate) {
            if (!open.TryGetValue(windowId, out var window)) return null;
            var shown = spaceId ?? window.ShownSpaceId;
            return (window.WorkspaceId, shown, window.Tab(shown));
        }
    }

    /// The open window over the workspace that returns the person to a tab of
    /// `spaceId`: `hostId`, the window that hosts the tab's page, while it is
    /// open; else one that shows the Space; else any. Null when no window over
    /// the workspace is open, since returning to a tab never opens one.
    internal Guid? ReturnWindow(Guid workspaceId, Guid spaceId, Guid hostId) {
        lock (gate) {
            var windows = open.Values.Where(window => window.WorkspaceId == workspaceId).ToArray();
            return (windows.FirstOrDefault(window => window.Id == hostId)
                ?? windows.FirstOrDefault(window => window.ShownSpaceId == spaceId)
                ?? windows.FirstOrDefault())?.Id;
        }
    }

    /// The attached workspace, or `UnknownWorkspace`.
    internal NativeSessionAuthority Workspace(Guid workspaceId) {
        lock (gate)
            return workspaces.TryGetValue(workspaceId, out var authority) ? authority : throw new Rejected(new UnknownWorkspace(workspaceId));
    }

    /// What the open window `windowId` shows on screen: the workspace it is
    /// over, the Space it shows and the cards of that Space it shows; null for
    /// a window that is not open.
    internal (Guid WorkspaceId, Guid SpaceId, IReadOnlyList<Guid> TabIds)? OnScreen(Guid windowId) {
        Guid workspaceId;
        lock (gate) {
            if (!open.TryGetValue(windowId, out var window)) return null;
            workspaceId = window.WorkspaceId;
        }
        // The session is read outside the device lock, as the windows' rules read it.
        var session = Attached(workspaceId)?.Current;
        lock (gate) {
            if (!open.TryGetValue(windowId, out var window)) return null;
            return (window.WorkspaceId, window.ShownSpaceId, session is null ? [] : window.OnScreen(session));
        }
    }

    /// The tabs the open windows over the workspace show on screen: the cards
    /// of the Space each one shows.
    internal IReadOnlySet<Guid> OnScreenTabs(Guid workspaceId) {
        // The session is read outside the device lock, as the windows' rules read it.
        if (Attached(workspaceId)?.Current is not { } session) return new HashSet<Guid>();
        return OnScreen(workspaceId, session);
    }

    /// The windows whose on-screen cards include the tab, including a shared pinned tab.
    internal Guid[] WindowsShowingTab(Guid workspaceId, Guid tabId) {
        if (Attached(workspaceId)?.Current is not { } session) return [];
        lock (gate) return [.. open.Values.Where(window => window.WorkspaceId == workspaceId && window.HasScreen
            && window.OnScreen(session).Contains(tabId)).Select(window => window.Id)];
    }

    /// Whether a window over the workspace shows `tabId` of `spaceId` on
    /// screen: the Space is the one it shows, and it shows the tab or another
    /// member of the tab's split.
    internal bool Shows(Guid workspaceId, Guid spaceId, Guid tabId) {
        // The session is read outside the device lock, so the two locks are not nested here.
        NativeSessionAuthority? workspace;
        lock (gate) workspace = workspaces.GetValueOrDefault(workspaceId);
        if (workspace?.Current.ViewedSpace(spaceId) is not { } space) return false;
        var split = space.Tabs.FirstOrDefault(tab => tab.Id == tabId)?.SplitGroupId;
        lock (gate)
            return open.Values.Any(window => window.WorkspaceId == workspaceId && window.HasScreen && window.ShownSpaceId == spaceId
                && window.Tab(spaceId) is { } shown
                && (shown == tabId || split is not null && space.Tabs.Any(tab => tab.Id == shown && tab.SplitGroupId == split)));
    }

    /// The Space of `profileId` the person may see; see `ShowableSpaceOf`.
    internal Guid? SpaceOf(Guid profileId) => ShowableSpaceOf(profileId)?.SpaceId;

    /// The Space of `profileId` the person may see, with the workspace that
    /// owns it rather than one that borrows it: held by an attached workspace,
    /// not locked and not being deleted. Of the Spaces of a group, which
    /// browse with one profile, it is the one the person used last. Null when
    /// no such Space holds the profile, or Spaces of more than one workspace do.
    internal (Guid WorkspaceId, Guid SpaceId)? ShowableSpaceOf(Guid profileId) {
        KeyValuePair<Guid, NativeSessionAuthority>[] attached;
        lock (gate) attached = [.. workspaces];
        var owners = attached.OrderByDescending(workspace => workspace.Value.Kind.OwnsSpaces)
            .SelectMany(workspace => workspace.Value.Current.Spaces.Where(space => space.ProfileId == profileId)
                .Select(space => (Workspace: workspace, Space: space))).DistinctBy(owner => owner.Space.Id).ToList();
        if (owners.Count == 0 || owners.Any(other => other.Workspace.Key != owners[0].Workspace.Key)) return null;
        var owner = owners[0].Workspace;
        var showable = owners.Select(other => other.Space)
            .Where(space => !owner.Value.IsDeleting(space.Id) && !owner.Value.IsLocked(space)).ToList();
        return showable.Count == 0 ? null : (owner.Key, showable.MaxBy(space => space.LastShownAt)!.Id);
    }

    /// The Spaces of the group that holds `spaceId`, in every attached
    /// workspace, `spaceId` among them.
    internal IReadOnlySet<Guid> GroupMembersOf(Guid spaceId) {
        KeyValuePair<Guid, NativeSessionAuthority>[] attached;
        lock (gate) attached = [.. workspaces];
        var members = new HashSet<Guid> { spaceId };
        foreach (var (_, workspace) in attached)
            if (workspace.Current.GroupOf(spaceId) is { } group) members.UnionWith(group.Members.Select(member => member.Id));
        return members;
    }

    /// Refused with `SpaceLocked` when a locked Space holds profile
    /// `profileId`: what the profile's engines keep is the grant's to reveal
    /// or erase, as the Space's own records are.
    internal void RefuseLockedProfile(Guid profileId) {
        if (LockedSpace(profileId) is { } spaceId) throw new Rejected(new SpaceLocked(spaceId));
    }

    /// The locked Space that holds profile `profileId`, or nil when none does.
    internal Guid? LockedSpace(Guid profileId) {
        KeyValuePair<Guid, NativeSessionAuthority>[] attached;
        lock (gate) attached = [.. workspaces];
        foreach (var (_, workspace) in attached) {
            foreach (var space in workspace.Current.Spaces.Where(space => space.ProfileId == profileId)) {
                if (workspace.IsLocked(space)) return space.Id;
            }
        }
        return null;
    }

    /// The workspaces closing the windows `windowIds` leaves without an open
    /// window, of a kind whose pages go with their windows, so each goes with
    /// its last window, and every page of it with that window.
    internal IReadOnlySet<Guid> EndingWorkspaces(IReadOnlySet<Guid> windowIds) {
        ArgumentNullException.ThrowIfNull(windowIds);
        lock (gate) {
            var ending = open.Values.Where(window => windowIds.Contains(window.Id)).Select(window => window.WorkspaceId).ToHashSet();
            ending.RemoveWhere(workspaceId => workspaces.GetValueOrDefault(workspaceId)?.Kind.SharesPagesAcrossWindows != false
                || open.Values.Any(window => window.WorkspaceId == workspaceId && !windowIds.Contains(window.Id)));
            return ending;
        }
    }

    /// The attached workspace, or null for one that is gone.
    internal NativeSessionAuthority? Attached(Guid workspaceId) {
        lock (gate) return workspaces.GetValueOrDefault(workspaceId);
    }

    /// The workspace the person's own Spaces live in: the session the core
    /// keeps in its file, or in a launch that keeps nothing, the one that keeps
    /// the app's preferences in its place. Null while neither is attached.
    internal (Guid WorkspaceId, NativeSessionAuthority Authority)? Persistent() {
        lock (gate) {
            if (persistentWorkspace is { } kept && workspaces.TryGetValue(kept, out var stored)) return (kept, stored);
            return workspaces.Where(attached => attached.Value.Kind.KeepsAppPreferences)
                .Select(attached => ((Guid, NativeSessionAuthority)?)(attached.Key, attached.Value)).FirstOrDefault();
        }
    }

    /// The Space a window may show: one the session holds that is not being deleted.
    internal static SpaceState? Available(SessionState session, Guid spaceId) =>
        session.PendingDeletion(spaceId) is not null ? null : session.ViewedSpace(spaceId);

    #endregion
}
