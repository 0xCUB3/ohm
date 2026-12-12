using System.Text.Json.Nodes;

using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Where a lift in a window's sidebar may drop, what each drop commits, and
/// the queries a window asks about a selection and "Split With Next Tab".
public sealed partial class BrowserContractsTests {
    /// The rule that refuses dropping `selection` at the end of the list of
    /// `section` or `folder`, as a lift reaching that list asks it.
    private static Rejection? ListRefusal(TestDevice device, Guid window, Guid space, TabSelection selection, TabPlacement section,
        Guid? folder) =>
        device.Query(new CanSend(new DropIntoList(device.Workspace, window, space, selection, section, folder, BeforeTabId: null,
            BeforeFolderId: null))).Refusal;

    /// The rule that refuses dropping `selection` on the Space `destination`.
    private static Rejection? SpaceRefusal(TestDevice device, Guid window, Guid space, TabSelection selection, Guid destination) =>
        device.Query(new CanSend(new DropOnSpace(device.Workspace, window, space, selection, destination))).Refusal;

    /// One tab lifted alone drops everywhere dragging one tab could: among the
    /// pinned tabs, on another Space, on the cards a window shows and around an
    /// open tab, even from a split, which it leaves.
    [Fact]
    public void ALoneTabDropsWhereDraggingOneTabCouldAndLeavesItsSplit() {
        var f = new OrderSpace();
        using var device = new TestDevice(f.Session);
        var window = device.Open(f.Space, (f.Space, f.C1));

        var targets = device.Query(new DropTargets(device.Workspace, window, f.Space, Picking(f.A)));

        Assert.Null(targets.Refusal);
        Assert.Equal(3 + 3, targets.Lists.Count);
        Assert.All(targets.Lists, list => Assert.Null(ListRefusal(device, window, f.Space, Picking(f.A), list.Section, list.FolderId)));
        Assert.Equal([f.Second, f.Third], targets.SpaceIds);
        Assert.All(targets.SpaceIds, space => Assert.Null(SpaceRefusal(device, window, f.Space, Picking(f.A), space)));
        Assert.Equal(new SplitDropTarget(f.C1, Refusal: null), targets.Split);
        Assert.Equal([f.C1, f.C2, f.C5], targets.FolderAroundTabIds);

        device.Send(new DropAroundTab(device.Workspace, window, f.Space, Picking(f.A), f.C1));
        var space = device.Authority.Current.Spaces[0];
        var folder = space.Tabs.Single(tab => tab.Id == f.A).FolderId;
        Assert.NotNull(folder);
        Assert.Equal([f.C1, f.A], space.Tabs.Where(tab => tab.FolderId == folder).Select(tab => tab.Id));
        Assert.Null(space.Tabs.Single(tab => tab.Id == f.A).SplitGroupId);
    }

    /// Any other lift drops as the batch intents act on a selection, and the
    /// drag keeps pinned tabs apart: they lift only with pinned tabs, move one
    /// at a time into the pinned tabs, and several stay in their Space and out
    /// of the cards a window shows. A folder never drops into itself.
    [Fact]
    public void ASelectionDropsWhereTheBatchIntentsAndTheDragRulesAllow() {
        var f = new OrderSpace();
        using var device = new TestDevice(f.Session);
        var window = device.Open(f.Space, (f.Space, f.C5));
        DropTargetList Targets(TabSelection selection) => device.Query(new DropTargets(device.Workspace, window, f.Space, selection));

        var two = Picking(f.C1, f.C2);
        var open = Targets(two);
        Assert.IsType<PinsOneTabAtATime>(ListRefusal(device, window, f.Space, two, TabPlacement.Pinned, null));
        Assert.All(open.Lists.Where(list => list.Section != TabPlacement.Pinned),
            list => Assert.Null(ListRefusal(device, window, f.Space, two, list.Section, list.FolderId)));
        Assert.All(open.SpaceIds, space => Assert.Null(SpaceRefusal(device, window, f.Space, two, space)));
        Assert.Null(open.Split!.Refusal);
        Assert.Equal([f.C5], open.FolderAroundTabIds);

        var pins = Picking(f.P1, f.P2);
        var pinned = Targets(pins);
        Assert.Null(ListRefusal(device, window, f.Space, pins, TabPlacement.Pinned, null));
        Assert.Null(ListRefusal(device, window, f.Space, pins, TabPlacement.Saved, null));
        Assert.All(pinned.SpaceIds, space => Assert.IsType<PinnedTabsStayPut>(SpaceRefusal(device, window, f.Space, pins, space)));
        Assert.IsType<PinnedTabsStayPut>(pinned.Split!.Refusal);

        var mixed = Targets(Picking(f.P1, f.C1));
        Assert.IsType<PinnedTabsDragAlone>(mixed.Refusal);
        Assert.Empty(mixed.Lists);

        TabSelection lifted = new([], [f.Open], [f.C3]);
        var folder = Targets(lifted);
        Assert.IsType<PinsOneTabAtATime>(ListRefusal(device, window, f.Space, lifted, TabPlacement.Pinned, null));
        Assert.Equal(new FolderCycle(f.Open), ListRefusal(device, window, f.Space, lifted, TabPlacement.Current, f.Open));
        Assert.Null(ListRefusal(device, window, f.Space, lifted, TabPlacement.Current, f.Shut));
        Assert.Null(ListRefusal(device, window, f.Space, lifted, TabPlacement.Saved, f.Kept));
        Assert.All(folder.SpaceIds, space => Assert.IsType<SelectionHoldsFolders>(SpaceRefusal(device, window, f.Space, lifted, space)));
        Assert.IsType<SelectionHoldsFolders>(folder.Split!.Refusal);
        Assert.Empty(folder.FolderAroundTabIds);

        // A window that no longer shows the Space refuses the lift itself.
        device.Send(new ShowSpace(window, f.Second));
        Assert.IsType<SelectionChanged>(Targets(Picking(f.C1)).Refusal);
    }

    /// A whole split dropped on a collapsed folder's row goes to the end of its
    /// inside and stays one split row there, hidden while the folder is collapsed.
    [Fact]
    public void AWholeSplitDropsOntoACollapsedFolderAndStaysOneSplitRow() {
        var f = new OrderSpace();
        using var device = new TestDevice(f.Session);
        var window = device.Open(f.Space, (f.Space, f.A));
        var split = Picking(f.A, f.B);

        Assert.Null(ListRefusal(device, window, f.Space, split, TabPlacement.Current, f.Shut));
        device.Send(new DropIntoList(device.Workspace, window, f.Space, split, TabPlacement.Current, f.Shut, BeforeTabId: null,
            BeforeFolderId: null));

        var space = device.Authority.Current.Spaces[0];
        var inside = space.Sidebar.Lists.Single(list => list.FolderId == f.Shut).Rows;
        Assert.Equal([f.C4, f.Split], inside.Select(row => row.Id));
        Assert.Same(SidebarRowKind.Split, inside[1].Kind);
        Assert.Equal([f.A, f.B], inside[1].Members);
        Assert.True(space.Folders.Single(folder => folder.Id == f.Shut).IsCollapsed);
        Assert.DoesNotContain(space.Stops(), stop => stop.Id == f.Split);
    }

    /// Preparing a mixed selection of a pin and a folder releases the pin in
    /// sidebar order and keeps the folder; pressing a released pin prepares no
    /// destinations and refuses with `PinnedTabsDragAlone`, while a pin alone
    /// lifts freely.
    [Fact]
    public void PreparingASidebarLiftReleasesMixedPinsAndRefusesAPressedReleasedPin() {
        var f = new OrderSpace();
        using var device = new TestDevice(f.Session);
        var window = device.Open(f.Space, (f.Space, f.C5));

        var mixedFolder = device.Query(new PrepareSidebarLift(device.Workspace, window, f.Space, PressedRowId: f.Open,
            TabIds: [f.P2, f.P1], FolderIds: [f.Open]));
        Assert.Equal([f.P1, f.P2], mixedFolder.ReleasedPinIds);
        Assert.Equal([new SelectedRoot(f.Open, SidebarRowKind.Folder)], mixedFolder.Picks.Roots);
        Assert.Equal([f.C3], mixedFolder.Picks.Members.Select(tab => tab.Id));
        Assert.Equal([f.Open], mixedFolder.Picks.FolderIds);
        Assert.Null(mixedFolder.Targets.Refusal);
        Assert.Equal([f.Second, f.Third], mixedFolder.Targets.SpaceIds);

        var pressedPin = device.Query(new PrepareSidebarLift(device.Workspace, window, f.Space, PressedRowId: f.P1,
            TabIds: [f.P1], FolderIds: [f.Open]));
        Assert.Equal([f.P1], pressedPin.ReleasedPinIds);
        Assert.Equal([f.C3], pressedPin.Picks.Members.Select(tab => tab.Id));
        Assert.IsType<PinnedTabsDragAlone>(pressedPin.Targets.Refusal);
        Assert.Empty(pressedPin.Targets.Lists);
        Assert.Empty(pressedPin.Targets.SpaceIds);
        Assert.Null(pressedPin.Targets.Split);
        Assert.Empty(pressedPin.Targets.FolderAroundTabIds);

        var alone = device.Query(new PrepareSidebarLift(device.Workspace, window, f.Space, PressedRowId: f.P1,
            TabIds: [f.P1], FolderIds: []));
        Assert.Empty(alone.ReleasedPinIds);
        Assert.Equal([f.P1], alone.Picks.Selection.MemberTabIds);
        Assert.Null(alone.Targets.Refusal);
        Assert.NotEmpty(alone.Targets.Lists);
        Assert.NotNull(alone.Targets.Split);
        Assert.Null(alone.Targets.Split!.Refusal);
    }

    /// Every `SidebarLandingPlace` case commits the exact same session state as
    /// sending its underlying `SidebarDrop` intent directly.
    [Fact]
    public void EachSidebarLandingPlaceCommitsTheSameSessionAsItsDirectDropIntent() {
        var f = new OrderSpace();
        var at = new DateTimeOffset(2026, 11, 29, 12, 0, 0, TimeSpan.Zero);
        var generated = Enumerable.Range(0, 8).Select(_ => Guid.NewGuid()).ToArray();

        void Matches(Guid shown, Func<Guid, Guid, PlaceSidebarLift> place, Func<Guid, Guid, SidebarDrop> direct) {
            using var viaPlace = new TestDevice(f.Session.DeepClone());
            using var viaDirect = new TestDevice(f.Session.DeepClone());
            viaPlace.Clock.Now = at;
            viaDirect.Clock.Now = at;
            viaPlace.Ids.Supply(generated);
            viaDirect.Ids.Supply(generated);
            var w1 = viaPlace.Open(f.Space, (f.Space, shown));
            var w2 = viaDirect.Open(f.Space, (f.Space, shown));
            viaPlace.Send(place(viaPlace.Workspace, w1));
            viaDirect.Send(direct(viaDirect.Workspace, w2));
            Assert.Equal(viaDirect.Authority.Current, viaPlace.Authority.Current);
        }

        // Gap before a tab row.
        Matches(f.C1,
            (ws, w) => new PlaceSidebarLift(ws, w, f.Space, Picking(f.C5),
                new SidebarListGap(TabPlacement.Current, FolderId: null, BeforeRowId: f.C2)),
            (ws, w) => new DropIntoList(ws, w, f.Space, Picking(f.C5),
                TabPlacement.Current, FolderId: null, BeforeTabId: f.C2, BeforeFolderId: null));

        // Gap before a folder row.
        Matches(f.C1,
            (ws, w) => new PlaceSidebarLift(ws, w, f.Space, Picking(f.C5),
                new SidebarListGap(TabPlacement.Current, FolderId: null, BeforeRowId: f.Open)),
            (ws, w) => new DropIntoList(ws, w, f.Space, Picking(f.C5),
                TabPlacement.Current, FolderId: null, BeforeTabId: null, BeforeFolderId: f.Open));

        // Gap before a split row when lifting its first member alone resolves
        // to the first remaining split member, matching the Mac's anchor rule.
        Matches(f.A,
            (ws, w) => new PlaceSidebarLift(ws, w, f.Space, Picking(f.A),
                new SidebarListGap(TabPlacement.Current, FolderId: null, BeforeRowId: f.Split)),
            (ws, w) => new DropIntoList(ws, w, f.Space, Picking(f.A),
                TabPlacement.Current, FolderId: null, BeforeTabId: f.B, BeforeFolderId: null));

        // Append into a collapsed folder.
        Matches(f.A,
            (ws, w) => new PlaceSidebarLift(ws, w, f.Space, Picking(f.A, f.B),
                new SidebarListGap(TabPlacement.Current, FolderId: f.Shut, BeforeRowId: null)),
            (ws, w) => new DropIntoList(ws, w, f.Space, Picking(f.A, f.B),
                TabPlacement.Current, FolderId: f.Shut, BeforeTabId: null, BeforeFolderId: null));

        // Tab centre (new folder around an open tab).
        Matches(f.C1,
            (ws, w) => new PlaceSidebarLift(ws, w, f.Space, Picking(f.A), new SidebarTabCentre(f.C1)),
            (ws, w) => new DropAroundTab(ws, w, f.Space, Picking(f.A), f.C1));

        // Space tile.
        Matches(f.C1,
            (ws, w) => new PlaceSidebarLift(ws, w, f.Space, Picking(f.C1, f.C2), new SidebarSpaceTile(f.Second)),
            (ws, w) => new DropOnSpace(ws, w, f.Space, Picking(f.C1, f.C2), f.Second));

        // Split slot on the window's shown tab.
        Matches(f.C1,
            (ws, w) => new PlaceSidebarLift(ws, w, f.Space, Picking(f.C5), new SidebarSplitSlot(f.C1, Index: 0)),
            (ws, w) => new DropIntoSplit(ws, w, f.Space, Picking(f.C5), f.C1, Index: 0));
    }

    /// A landing place refuses a gone row, a split slot whose tab the window no
    /// longer shows, a locked Space, or several pins to another Space, and
    /// leaves the session unchanged.
    [Fact]
    public void PlaceSidebarLiftRefusesStaleRowsWrongSplitTabLockedSpaceAndMultiplePins() {
        var f = new OrderSpace();
        using var device = new TestDevice(f.Session);
        var window = device.Open(f.Space, (f.Space, f.C1));
        var before = device.Authority.Current;

        // Gone row.
        Assert.IsType<InvalidFolderPlacement>(Assert.Throws<Rejected>(() => device.Send(new PlaceSidebarLift(
            device.Workspace, window, f.Space, Picking(f.C5),
            new SidebarListGap(TabPlacement.Current, FolderId: null, BeforeRowId: Guid.NewGuid())))).Rejection);

        // Split slot naming a tab the window is not showing.
        Assert.IsType<SelectionChanged>(Assert.Throws<Rejected>(() => device.Send(new PlaceSidebarLift(
            device.Workspace, window, f.Space, Picking(f.C5),
            new SidebarSplitSlot(f.C2, Index: 1)))).Rejection);

        // Several pins to another Space.
        Assert.IsType<PinnedTabsStayPut>(Assert.Throws<Rejected>(() => device.Send(new PlaceSidebarLift(
            device.Workspace, window, f.Space, Picking(f.P1, f.P2),
            new SidebarSpaceTile(f.Second)))).Rejection);

        Assert.Equal(before, device.Authority.Current);

        // Locked Space refuses both preparation and placement without changing the session.
        device.Send(new SetSpaceAccess(device.Workspace, f.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        var locked = device.Authority.Current;
        var prepared = device.Query(new PrepareSidebarLift(device.Workspace, window, f.Space, f.C1, [f.C1], []));
        Assert.IsType<SpaceLocked>(prepared.Targets.Refusal);
        Assert.Empty(prepared.Picks.Members);
        Assert.Empty(prepared.ReleasedPinIds);
        Assert.IsType<SpaceLocked>(Assert.Throws<Rejected>(() => device.Send(new PlaceSidebarLift(
            device.Workspace, window, f.Space, Picking(f.C5),
            new SidebarListGap(TabPlacement.Current, FolderId: null, BeforeRowId: f.C2)))).Rejection);
        Assert.Equal(locked, device.Authority.Current);
    }

    /// Every `Change` named in `PrepareSidebarLift`'s `[RefreshedBy]` list is
    /// emitted by a state change that alters the query's answer or availability.
    [Fact]
    public void PrepareSidebarLiftRefreshedByCoversEveryAffectingChange() {
        var f = new OrderSpace();
        using var device = new TestDevice(f.Session);
        var window = device.Open(f.Space, (f.Space, f.C1));
        PreparedSidebarLift Ask(Guid pressed, Guid[] tabs, Guid[] folders) =>
            device.Query(new PrepareSidebarLift(device.Workspace, window, f.Space, pressed, tabs, folders));

        // 1. SidebarChanged + TabsChanged: moving C2 into Open removes it from top-level FolderAroundTabIds.
        var baseline = Ask(f.C5, [f.C5], []);
        Assert.Contains(f.C2, baseline.Targets.FolderAroundTabIds);
        var moved = device.Send(new MoveTab(device.Workspace, f.Space, f.C2, TabPlacement.Current, f.Open, null, false));
        Assert.Contains(moved, change => change is SidebarChanged);
        Assert.Contains(moved, change => change is TabsChanged);
        Assert.DoesNotContain(f.C2, Ask(f.C5, [f.C5], []).Targets.FolderAroundTabIds);

        // 2. FoldersChanged: creating a folder adds a list target.
        int listsBefore = Ask(f.C5, [f.C5], []).Targets.Lists.Count;
        var foldered = device.Send(new CreateFolder(device.Workspace, f.Space, Guid.NewGuid(), TabPlacement.Current, null,
            "Extra", FolderState.DefaultColor, FolderState.DefaultSymbol, [f.C1], false));
        Assert.Contains(foldered, change => change is FoldersChanged);
        Assert.Equal(listsBefore + 1, Ask(f.C5, [f.C5], []).Targets.Lists.Count);

        // 3. SpacesChanged: reordering Spaces changes Targets.SpaceIds order.
        var reordered = device.Send(new ReorderSpaces(device.Workspace, [f.Space, f.Third, f.Second]));
        Assert.Contains(reordered, change => change is SpacesChanged);
        Assert.Equal([f.Third, f.Second], Ask(f.C5, [f.C5], []).Targets.SpaceIds);

        // 4. WorkspaceChanged: marking a Space pending deletion removes it from Targets.SpaceIds.
        var deleting = device.Send(new BeginDeletingSpace(device.Workspace, window, f.Third, Guid.NewGuid()));
        Assert.Contains(deleting, change => change is WorkspaceChanged);
        Assert.Equal([f.Second], Ask(f.C5, [f.C5], []).Targets.SpaceIds);

        // 5. SpaceSettingsChanged: requiring authentication locks the Space and refuses the lift.
        var guarded = device.Send(new SetSpaceAccess(device.Workspace, f.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.Contains(guarded, change => change is SpaceSettingsChanged);
        Assert.IsType<SpaceLocked>(Ask(f.C5, [f.C5], []).Targets.Refusal);

        // 6. SpaceLockChanged: unlocking the Space restores lift targets.
        var request = Guid.NewGuid();
        var began = device.Send(new BeginUnlockingSpace(device.Workspace, f.Space, request));
        var unlocked = device.Send(new FinishUnlockingSpace(f.Space, request, Authenticated: true));
        Assert.Contains(began.Concat(unlocked), change => change is SpaceLockChanged);
        Assert.Null(Ask(f.C5, [f.C5], []).Targets.Refusal);

        // 7. WindowChanged: showing another tab changes Targets.Split.TabId, and showing another Space refuses with SelectionChanged.
        var shownTab = device.Send(new ShowTab(window, f.Space, f.C2));
        Assert.Contains(shownTab, change => change is WindowChanged);
        Assert.Equal(f.C2, Ask(f.C5, [f.C5], []).Targets.Split!.TabId);
        var shownSpace = device.Send(new ShowSpace(window, f.Second));
        Assert.Contains(shownSpace, change => change is WindowChanged);
        Assert.IsType<SelectionChanged>(Ask(f.C5, [f.C5], []).Targets.Refusal);

        // 8. WindowClosed: closing the window refuses the query with WindowNotOpen.
        var closedWindow = device.Send(new CloseWindow(window));
        Assert.Contains(closedWindow, change => change is WindowClosed);
        Assert.IsType<WindowNotOpen>(Assert.Throws<Rejected>(() => Ask(f.C5, [f.C5], [])).Rejection);

        // 9. WorkspaceClosed: closing the workspace refuses the query with UnknownWorkspace even from an open window.
        var otherWorkspace = device.Attach(new OrderSpace().Session);
        var otherWindow = device.OpenIn(otherWorkspace, device.Session(otherWorkspace).Current.Spaces[0].Id);
        var closedWorkspace = device.Send(new CloseWorkspace(device.Workspace));
        Assert.Contains(closedWorkspace, change => change is WorkspaceClosed);
        Assert.IsType<UnknownWorkspace>(Assert.Throws<Rejected>(() =>
            device.Query(new PrepareSidebarLift(device.Workspace, otherWindow, f.Space, f.C5, [f.C5], []))).Rejection);
    }

    /// A session whose first Space holds, in order: pinned tabs P1 and P2, a
    /// saved tab S1 in the collapsed saved folder Kept, a saved tab S2, open tabs
    /// C1, the split A B, the Start Page N, C2, C3 in the open folder Open, C4 in
    /// the collapsed open folder Shut, and C5. Its sidebar shows, in order: P1,
    /// P2, Kept, S2, C1, the split, C2, Open, C3, Shut, C5. Two more Spaces hold
    /// one tab each. `extraPinned` more pinned tabs follow P2, and `extraMembers`
    /// more tabs of the split follow B.
    private sealed class OrderSpace {
        public Guid Space { get; } = Guid.NewGuid();
        public Guid Second { get; } = Guid.NewGuid();
        public Guid Third { get; } = Guid.NewGuid();
        public Guid P1 { get; } = Guid.NewGuid();
        public Guid P2 { get; } = Guid.NewGuid();
        public Guid S1 { get; } = Guid.NewGuid();
        public Guid S2 { get; } = Guid.NewGuid();
        public Guid C1 { get; } = Guid.NewGuid();
        public Guid A { get; } = Guid.NewGuid();
        public Guid B { get; } = Guid.NewGuid();
        public Guid N { get; } = Guid.NewGuid();
        public Guid C2 { get; } = Guid.NewGuid();
        public Guid C3 { get; } = Guid.NewGuid();
        public Guid C4 { get; } = Guid.NewGuid();
        public Guid C5 { get; } = Guid.NewGuid();
        public Guid Kept { get; } = Guid.NewGuid();
        public Guid Open { get; } = Guid.NewGuid();
        public Guid Shut { get; } = Guid.NewGuid();
        public Guid Split { get; } = Guid.NewGuid();
        public Guid SecondTab { get; } = Guid.NewGuid();
        public Guid ThirdTab { get; } = Guid.NewGuid();
        public JsonNode Session { get; }

        /// The tab each stop shows, in order, while the saved section is expanded.
        public Guid[] Stops => [P1, P2, S2, C1, A, C2, C3, C5];

        public OrderSpace(bool savedExpanded = true, int extraPinned = 0, int extraMembers = 0) {
            Session = SavedSession().Document["session"]!;
            Session.AsObject().Remove("disposableSeedMarker");
            Session.AsObject().Remove("selectedSpaceID");
            var space = Session["spaces"]![0]!.AsObject();
            space["id"] = SwiftId(Space);
            space["isSavedTabsExpanded"] = savedExpanded;
            space["tabs"] = new JsonArray([Tab(P1, "pinned"), Tab(P2, "pinned"),
                .. Enumerable.Range(0, extraPinned).Select(_ => Tab(Guid.NewGuid(), "pinned")), Tab(S1, "saved", Kept), Tab(S2, "saved"),
                Tab(C1, "current"), Tab(A, "current", split: Split), Tab(B, "current", split: Split),
                .. Enumerable.Range(0, extraMembers).Select(_ => Tab(Guid.NewGuid(), "current", split: Split)),
                Tab(N, "current", startPage: true), Tab(C2, "current"), Tab(C3, "current", Open), Tab(C4, "current", Shut), Tab(C5, "current")]);
            space["folders"] = new JsonArray(Folder(Kept, "saved", collapsed: true), Folder(Open, "current", collapsed: false),
                Folder(Shut, "current", collapsed: true));
            space["splitGroups"] = new JsonArray();
            space.Remove("selectedTabID");
            Session["spaces"]!.AsArray().Add(Other(space, Second, SecondTab));
            Session["spaces"]!.AsArray().Add(Other(space, Third, ThirdTab));
        }

        private static JsonObject Other(JsonObject first, Guid id, Guid tab) {
            var other = first.DeepClone().AsObject();
            other["id"] = SwiftId(id);
            other["profile"] = new JsonObject { ["id"] = Guid.NewGuid().ToString() };
            other["tabs"] = new JsonArray(Tab(tab, "current"));
            other["folders"] = new JsonArray();
            other["history"] = new JsonArray();
            return other;
        }

        private static JsonObject Tab(Guid id, string placement, Guid? folder = null, Guid? split = null, bool startPage = false) => new() {
            ["id"] = SwiftId(id),
            ["title"] = "Page",
            ["url"] = startPage ? null : $"https://order.example/{id}",
            ["placement"] = placement,
            ["savedURL"] = placement == "current" || startPage ? null : $"https://order.example/{id}",
            ["folderID"] = folder is { } folderId ? SwiftId(folderId) : null,
            ["splitGroupID"] = split is { } group ? SwiftId(group) : null,
            ["symbol"] = "globe",
            ["lastActivatedAt"] = 800000000.0
        };

        private static JsonObject Folder(Guid id, string location, bool collapsed) => new() {
            ["id"] = SwiftId(id),
            ["title"] = "Folder",
            ["location"] = location,
            ["isCollapsed"] = collapsed
        };
    }
}
