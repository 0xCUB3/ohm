using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// A Space: its <see cref="Settings"/>, its tabs, folders and split metadata, and the
/// history and archive it keeps. Every Space has a profile of its own,
/// <see cref="OwnProfileId"/>, which never changes and no other Space has. A Space
/// browses with <see cref="ProfileId"/>: its own, unless its
/// <see cref="Membership"/> makes it a Sub-Space of another Space's session, while its
/// own profile waits unused. <see cref="Membership"/> is null for a Space that never
/// joined a group.
public sealed record SpaceState(
    Guid Id,
    Guid OwnProfileId,
    SpaceSettings Settings,
    IReadOnlyList<FolderState> Folders,
    IReadOnlyList<TabState> Tabs,
    IReadOnlyList<SplitGroupState> SplitGroups,
    IReadOnlyList<ArchivedTabState> ArchivedTabs,
    IReadOnlyList<HistoryEntryState> History,
    SpaceMembership? Membership = null) {
    #region Types

    /// What an earlier version had the Space's chats told, and when someone
    /// wrote or cleared it.
    internal sealed record WrittenInstructions(string Text, DateTimeOffset ModifiedAt);

    /// An outline with the lists it was resolved from.
    private sealed class ResolvedSidebar(IReadOnlyList<TabState> tabs, IReadOnlyList<FolderState> folders, SidebarOutline outline) {
        public SidebarOutline? Outline(IReadOnlyList<TabState> currentTabs, IReadOnlyList<FolderState> currentFolders) =>
            ReferenceEquals(tabs, currentTabs) && ReferenceEquals(folders, currentFolders) ? outline : null;
    }

    #endregion

    #region Variables

    /// Collections are owned when constructed or replaced on a copy.
    public IReadOnlyList<FolderState> Folders {
        get;
        init => field = [.. value];
    } = [.. Folders];

    public IReadOnlyList<TabState> Tabs {
        get;
        init => field = [.. value];
    } = [.. Tabs];

    public IReadOnlyList<SplitGroupState> SplitGroups {
        get;
        init => field = [.. value];
    } = [.. SplitGroups];

    public IReadOnlyList<ArchivedTabState> ArchivedTabs {
        get;
        init => field = [.. value];
    } = [.. ArchivedTabs];

    public IReadOnlyList<HistoryEntryState> History {
        get;
        init => field = [.. value];
    } = [.. History];

    /// The profile the Space browses with: the session it shares as a
    /// Sub-Space, or took over as a primary, otherwise its own.
    [Resolved]
    public Guid ProfileId => Membership?.SharedProfileId ?? OwnProfileId;

    /// The Space whose pinned tabs the Space's sidebar shows in place of its
    /// own, which it keeps hidden meanwhile: its primary, while it is a Sub-Space whose
    /// group shares pinned tabs; null while it shows its own.
    [Resolved]
    public Guid? PinOwnerId => Membership?.PrimaryId is { } primary && !Settings.SeparatesPinnedTabs ? primary : null;

    /// The primary whose session the Space joined, or null for a primary or a
    /// Space on its own.
    internal Guid? PrimaryId => Membership?.PrimaryId;

    /// For the Space as its sidebar shows it, the Space whose pinned tabs it
    /// holds in place of its own; null for the Space as it is stored. See
    /// `SessionState.Viewed`.
    internal Guid? ViewsPinsOf { get; init; }

    /// Nothing reads or changes these now. Files and sync carry them on, so
    /// the person's words stay where they wrote them and on their older devices.
    internal WrittenInstructions? Instructions { get; init; }

    /// When a tab of the Space was last shown, or the earliest time when it
    /// holds none.
    internal DateTimeOffset LastShownAt => Tabs.Count == 0 ? DateTimeOffset.MinValue : Tabs.Max(tab => tab.LastActivatedAt);

    /// What the Space's sidebar lists, resolved from its tabs and folders. It is
    /// resolved once for the lists it reads; a copy made with <c>with</c> keeps it only
    /// while it holds the same tab and folder lists.
    [Resolved]
    public SidebarOutline Sidebar {
        get {
            if (sidebar?.Outline(Tabs, Folders) is { } outline) return outline;
            var resolved = SidebarOutline.Of(Tabs, Folders);
            sidebar = new ResolvedSidebar(Tabs, Folders, resolved);
            return resolved;
        }
    }

    private ResolvedSidebar? sidebar;

    /// The complete sidebar and tabs a Sub-Space shows when it shares its
    /// primary's pins. Sent with read-model snapshots, never stored.
    [Resolved]
    public SharedPinSidebar? SharedPins => PublishedSharedPins;

    internal SharedPinSidebar? PublishedSharedPins { get; init; }

    #endregion

    #region Actions - Sidebar

    /// Whether a person steps through the section's rows: a section they may
    /// collapse shows them while the Space keeps its saved tabs expanded, and
    /// the tabs agents opened are never among them.
    public bool Shows(TabPlacement section) {
        ArgumentNullException.ThrowIfNull(section);
        return section.IsPersons && (!section.IsCollapsible || Settings.IsSavedTabsExpanded);
    }

    /// The rows a person steps through in the Space's sidebar, in order; see
    /// <see cref="SidebarOutline.Stops"/>.
    public IReadOnlyList<SidebarRow> Stops() => Sidebar.Stops(Folders, Shows);

    /// The tab the Space shows when its selection is gone or no window chose one:
    /// the first open tab, else the first pinned one, else the first saved one, among those
    /// its sidebar shows and its Start Pages; see <see cref="SidebarOutline.FallbackTab"/>.
    public Guid? FallbackTab() => Sidebar.FallbackTab(Tabs, Folders, Shows);

    /// The tab one step in <paramref name="direction"/> from the shown tab shows,
    /// or null; see <see cref="SidebarOutline.Step"/>.
    public Guid? Step(Guid shownTabId, AdjacentDirection direction) => Sidebar.Step(shownTabId, direction, Folders, Shows);

    /// The tab beside <paramref name="tabId"/> that <paramref name="available"/> holds,
    /// or null; see <see cref="SidebarOutline.Neighbor"/>.
    public Guid? Neighbor(Guid tabId, IReadOnlySet<Guid> available) => Sidebar.Neighbor(tabId, available, Folders, Shows);

    /// The Space as a menu row draws it: its ohm, from its symbol and look.
    internal MenuIcon MenuIcon => new SpaceOhmMenuIcon(Settings.Symbol, Settings.Look);

    /// The tab "Split With Next Tab" would add to the split of the shown tab
    /// <paramref name="shownTabId"/>: the first tab row after the row that holds it, in
    /// the same list of the sidebar, whose tab is in no split; or null. A Start Page,
    /// which the sidebar lists nowhere, has none.
    public Guid? SplitCandidate(Guid shownTabId) {
        foreach (var list in Sidebar.Lists) {
            int shown = -1;
            for (int index = 0; index < list.Rows.Count && shown < 0; index++)
                if (!list.Rows[index].Kind.OpensList && list.Rows[index].Members.Contains(shownTabId)) shown = index;
            if (shown < 0) continue;
            var grouped = Tabs.Where(tab => tab.SplitGroupId is not null).Select(tab => tab.Id).ToHashSet();
            return list.Rows.Skip(shown + 1).FirstOrDefault(row => row.Kind == SidebarRowKind.Tab && !grouped.Contains(row.Id))?.Id;
        }
        return null;
    }

    /// The split row the sidebar draws holding `tabId`, or null when it draws
    /// the tab in no split.
    internal SidebarRow? SplitRowContaining(Guid tabId) =>
        Sidebar.Lists.SelectMany(list => list.Rows).FirstOrDefault(row => row.Kind.GroupsTabs && row.Members.Contains(tabId));

    /// The members of the split row the sidebar draws for the split `groupId`,
    /// in order, or none when it draws no such row.
    internal IReadOnlyList<Guid> SplitMembers(Guid groupId) =>
        Sidebar.Lists.SelectMany(list => list.Rows).FirstOrDefault(row => row.Kind.GroupsTabs && row.Id == groupId)?.Members ?? [];

    /// Every folder of `sections`, in the order the sidebar lists them, each
    /// with its place among the folders around it, "Parent › Child", as the
    /// Mac's `SpaceModel.folderChoices(in:)` names them.
    internal IReadOnlyList<(FolderState Folder, string PathTitle)> FolderChoices(params TabPlacement[] sections) {
        var byId = Folders.DistinctBy(folder => folder.Id).ToDictionary(folder => folder.Id);
        var choices = new List<(FolderState, string)>();
        void Walk(IReadOnlyList<SidebarRow> rows, string? path) {
            foreach (var row in rows) {
                if (!row.Kind.OpensList || !byId.TryGetValue(row.Id, out var folder)) continue;
                var title = path is null ? folder.Title : $"{path} › {folder.Title}";
                choices.Add((folder, title));
                Walk(Inside(folder.Id), title);
            }
        }
        foreach (var section in sections) Walk(Top(section), path: null);
        return choices;
    }

    /// `folderId` and every folder inside it, however deep.
    internal IReadOnlySet<Guid> FolderAndDescendants(Guid folderId) {
        var found = new HashSet<Guid> { folderId };
        for (bool grew = true; grew;) {
            grew = false;
            foreach (var folder in Folders) {
                if (folder.ParentId is { } parent && found.Contains(parent) && found.Add(folder.Id)) grew = true;
            }
        }
        return found;
    }

    /// Where a tab taken out of `folderId` goes at the top level of the open
    /// tabs: just after the outermost folder around it, before the row that
    /// follows that folder, as the Mac's `SidebarListModel.placement(after:)`
    /// places it.
    internal (Guid? BeforeTabId, Guid? BeforeFolderId) SlotAfterOutermostFolder(Guid folderId) {
        var byId = Folders.DistinctBy(folder => folder.Id).ToDictionary(folder => folder.Id);
        var outer = folderId;
        var seen = new HashSet<Guid> { folderId };
        while (byId.TryGetValue(outer, out var folder) && folder.ParentId is { } parent && seen.Add(parent)) outer = parent;
        var rows = Top(TabPlacement.Current);
        int index = -1;
        for (int candidate = 0; candidate < rows.Count && index < 0; candidate++) {
            if (rows[candidate].Id == outer) index = candidate;
        }
        if (index < 0 || index + 1 >= rows.Count) return (null, null);
        var next = rows[index + 1];
        return next.Kind.OpensList ? (null, next.Id) : (next.Members.Count > 0 ? next.Members[0] : next.Id, null);
    }

    /// Every tab `folderId` holds, however deep, in the order the sidebar
    /// lists them.
    internal IReadOnlyList<Guid> TabIdsInFolder(Guid folderId) {
        var tabs = new List<Guid>();
        var visited = new HashSet<Guid>();
        void Walk(Guid id) {
            if (!visited.Add(id)) return;
            foreach (var row in Inside(id)) {
                if (row.Kind.OpensList) Walk(row.Id);
                else tabs.AddRange(row.Members);
            }
        }
        Walk(folderId);
        return tabs;
    }

    /// The rows at the top level of `section`.
    private IReadOnlyList<SidebarRow> Top(TabPlacement section) =>
        Sidebar.Lists.FirstOrDefault(list => list.FolderId is null && list.Section == section)?.Rows ?? [];

    /// The rows inside the folder `folderId`.
    private IReadOnlyList<SidebarRow> Inside(Guid folderId) =>
        Sidebar.Lists.FirstOrDefault(list => list.FolderId == folderId)?.Rows ?? [];

    #endregion

    #region Actions - Loading

    /// The tabs a window shows without loading a page: those among
    /// <paramref name="loaded"/>, whose page is loaded, and those with no page to load, a
    /// Start Page or a native view. With no <paramref name="loaded"/> tabs known, only
    /// those with no page to load.
    internal IReadOnlySet<Guid> ShownWithoutLoading(IReadOnlySet<Guid>? loaded) =>
        Tabs.Where(tab => !tab.Surface.ShowsPage || loaded?.Contains(tab.Id) == true).Select(tab => tab.Id).ToHashSet();

    #endregion

    #region Actions - Imports

    /// The name and look the Space has, as a review or a setup offers them.
    internal SpaceCustomization Customization => new(Settings.Name, Settings.Symbol, Settings.Accent, Settings.Look);

    /// The first of `destinations` not in `joined` whose name matches this
    /// Space's. Two Space names match on letters and digits only, ignoring
    /// case, accents and width; a name with neither never matches.
    internal SpaceState? Joining(IReadOnlyList<SpaceState> destinations, IReadOnlySet<Guid> joined) {
        string key = FolderState.MatchKey(Settings.Name);
        return key.Length == 0 ? null
            : destinations.FirstOrDefault(existing => !joined.Contains(existing.Id) && FolderState.MatchKey(existing.Settings.Name) == key);
    }

    /// This Space's tabs at an address `other` holds a tab at.
    internal Guid[] TabsAlsoIn(SpaceState other) {
        var keys = other.TabKeys();
        return [.. Tabs.Where(tab => tab.Url is not null && keys.Contains(UrlKey(tab.Url))).Select(tab => tab.Id)];
    }

    private HashSet<string> TabKeys() =>
        Tabs.Where(tab => tab.Url is not null).Select(tab => UrlKey(tab.Url!)).ToHashSet(StringComparer.Ordinal);

    /// The key two tab addresses match on: the address a history visit would
    /// record, or the address itself when history would not record it.
    private static string UrlKey(string url) => new WebAddress(url).Normalized ?? url;

    #endregion

    #region Actions - Settings

    /// The Space with `settings`, or itself when it already has them, so an
    /// edit that changes nothing publishes nothing.
    internal SpaceState Configured(SpaceSettings settings) => settings == Settings ? this : this with { Settings = settings };

    /// What removing this Space's lock asks the device owner and sends once
    /// authenticated, matching `BrowserSpaceAccessController.updatePolicy`.
    internal BeginSpaceLockRemoval LockRemoval(Guid workspaceId) => new(
        Id,
        SpaceQuestionLabel.UnlockReason.WithName(Settings.Name),
        SpaceQuestionLabel.LockChangeFailed.WithName(Settings.Name),
        SpaceQuestionLabel.SpaceRelocked.WithName(Settings.Name),
        new SetSpaceAccess(workspaceId, Id, SpaceAccessPolicy.Open));

    #endregion

    #region Actions - History and archive

    /// The Space without the history entries `removes` picks, or itself when
    /// it picks none.
    internal SpaceState WithoutHistory(Func<HistoryEntryState, bool> removes) => WithoutHistory((entry, _) => removes(entry));

    /// The Space without the history entries `removes` picks by entry and
    /// position, or itself when it picks none.
    internal SpaceState WithoutHistory(Func<HistoryEntryState, int, bool> removes) {
        IReadOnlyList<HistoryEntryState> kept = [.. History.Where((entry, index) => !removes(entry, index))];
        return kept.Count == History.Count ? this : this with { History = kept };
    }

    /// The Space without the history and archive entries older at `now` than
    /// it keeps them, or itself when none are.
    internal SpaceState Retained(DateTimeOffset now) {
        var retention = Settings.BrowsingPreferences.DataRetention;
        var seconds = StoredSessionCodec.Seconds(now);
        var space = this;
        if (retention.History.Lifetime is { } history) {
            var expired = DataRetention.Expired(Seconds(History.Select(entry => entry.LastVisitedAt)), seconds,
                history.TotalSeconds).ToHashSet();
            space = space.WithoutHistory((_, index) => expired.Contains(index));
        }
        if (retention.Archive.Lifetime is { } archive) {
            var expired = DataRetention.Expired(Seconds(ArchivedTabs.Select(archived => archived.ArchivedAt)), seconds,
                archive.TotalSeconds).ToHashSet();
            if (expired.Count > 0) space = space with { ArchivedTabs = [.. ArchivedTabs.Where((_, index) => !expired.Contains(index))] };
        }
        return space;
    }

    /// The Space with its open tabs unused at `now` for longer than its
    /// cleanup lifetime archived, keeping `kept`, or itself when none are.
    internal SpaceState CleanedUp(DateTimeOffset now, IReadOnlySet<Guid>? kept) {
        if (Settings.BrowsingPreferences.CurrentTabCleanup.Lifetime is not { } lifetime) return this;
        var edited = BrowserTabCollection.Restore(this);
        edited.CleanupCurrentTabs(null, lifetime, now, kept?.ToArray());
        return Tabs.SequenceEqual(edited.TabStates) ? this : edited.Capture(this);
    }

    /// The dates as the stored format's seconds, which the removal policies read.
    private static double[] Seconds(IEnumerable<DateTimeOffset> dates) => dates.Select(StoredSessionCodec.Seconds).ToArray();

    #endregion

    #region Actions - Tabs closed elsewhere

    /// The tabs another device closed while a window here showed them: each is
    /// in the archive, as every device has it, and stays open here until no
    /// window shows it. It syncs as the archived tab it is.
    internal IEnumerable<Guid> ClosedElsewhere => ArchivedTabs.Count == 0 ? []
        : Tabs.Select(tab => tab.Id).Intersect(ArchivedTabs.Select(archived => archived.Tab.Id));

    /// The Space without its tabs `closed` names, on a Start Page when none is left.
    internal SpaceState Closing(IReadOnlySet<Guid> closed, DateTimeOffset now) {
        if (!Tabs.Any(tab => closed.Contains(tab.Id))) return this;
        IReadOnlyList<TabState> open = [.. Tabs.Where(tab => !closed.Contains(tab.Id))];
        return this with { Tabs = open.Count > 0 ? open : [TabState.NewStartPage(Guid.NewGuid(), now)] };
    }

    /// The Space, an edit of `before`, with what the edit did to the tabs
    /// another device closed settled: one the person went on using, by loading
    /// a page or placing it, is open again everywhere, and one they closed is
    /// in the archive once.
    internal SpaceState Settling(SpaceState before) {
        var closed = before.ClosedElsewhere.ToHashSet();
        if (closed.Count == 0) return this;
        var was = before.Tabs.Where(tab => closed.Contains(tab.Id)).ToDictionary(tab => tab.Id);
        var used = Tabs.Where(tab => was.TryGetValue(tab.Id, out var old) && (tab.Url != old.Url || tab.Placement != old.Placement
            || tab.FolderId != old.FolderId || tab.CustomTitle != old.CustomTitle)).Select(tab => tab.Id).ToHashSet();
        return this with { ArchivedTabs = [.. ArchivedTabs.Where(archived => !used.Contains(archived.Tab.Id)).DistinctBy(archived => archived.Tab.Id)] };
    }

    #endregion

    #region Actions - Equality

    public bool Equals(SpaceState? other) => ReferenceEquals(this, other) || other is not null
        && Id == other.Id
        && OwnProfileId == other.OwnProfileId
        && Membership == other.Membership
        && Settings == other.Settings
        && Folders.SequenceEqual(other.Folders)
        && Tabs.SequenceEqual(other.Tabs)
        && SplitGroups.SequenceEqual(other.SplitGroups)
        && ArchivedTabs.SequenceEqual(other.ArchivedTabs)
        && History.SequenceEqual(other.History);

    public override int GetHashCode() => HashCode.Combine(Id, OwnProfileId, Settings.Name, Tabs.Count, Settings.AccessPolicy);

    #endregion
}
