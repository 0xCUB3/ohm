using System.Text.Json.Nodes;

using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// What the core publishes with the sidebar for every platform to draw: how
/// many tabs each list holds, whether Clear Other Tabs has anything to clear
/// in a window, and the deck of icons a shown split draws.
public sealed partial class BrowserContractsTests {
    /// Each list counts the tabs it holds, however deep, so moving a tab from
    /// one folder to another republishes every list on the way out and on the
    /// way in, and nothing else; a new title or address republishes none.
    [Fact]
    public void ATabMoveRepublishesTheListsOnBothChainsAndATitleOrAddressNone() {
        var fixture = new BatchSpace();
        var inner = fixture.Nest();
        using var device = new TestDevice(fixture.Session);
        var window = device.Open(fixture.Space, (fixture.Space, fixture.Open));
        var lists = device.Authority.Current.KnownSpace(fixture.Space).Sidebar.Lists;
        Assert.Equal((1, 7, 3, 1, 2), (Count(lists, TabPlacement.Saved, null), Count(lists, TabPlacement.Current, null),
            Count(lists, TabPlacement.Current, fixture.OpenFolder), Count(lists, TabPlacement.Saved, fixture.SavedFolder),
            Count(lists, TabPlacement.Current, inner.Folder)));

        var renamed = device.Send(new RenameTab(device.Workspace, fixture.Space, fixture.Last, "Renamed"));
        Assert.Contains(renamed, change => change is TabsChanged);
        Assert.DoesNotContain(renamed, change => change is SidebarChanged);

        var page = device.ShowPage(window, fixture.Space, fixture.Open,
            PageSnapshot.Blank with { Url = $"https://batch.example/{fixture.Open}", Title = "Page" });
        var navigated = device.Report(new NavigationFinished(page, "https://WWW.Moved.example/a%20b", "Moved"));
        var tab = navigated.OfType<TabsChanged>().SelectMany(change => change.Updated).Single(candidate => candidate.Id == fixture.Open);
        Assert.Equal(new AddressLines("Moved.example", "/a b"), tab.DisplayAddress);
        Assert.DoesNotContain(navigated, change => change is SidebarChanged);

        var moved = device.Send(new MoveTab(device.Workspace, fixture.Space, fixture.Filed, TabPlacement.Saved, fixture.SavedFolder,
            BeforeTabId: null, LeavesSplit: false));
        var sidebar = Assert.Single(moved.OfType<SidebarChanged>());
        Assert.Empty(sidebar.RemovedFolderIds);
        Assert.Equal(new Dictionary<(TabPlacement, Guid?), int> {
            [(TabPlacement.Current, null)] = 6,
            [(TabPlacement.Current, fixture.OpenFolder)] = 2,
            [(TabPlacement.Saved, null)] = 2,
            [(TabPlacement.Saved, fixture.SavedFolder)] = 2
        }, sidebar.Lists.ToDictionary(list => (list.Section, list.FolderId), list => list.TabCount));

        static int Count(IReadOnlyList<SidebarList> lists, TabPlacement section, Guid? folder) =>
            lists.Single(list => list.Section == section && list.FolderId == folder).TabCount;
    }

    /// A window offers Clear Other Tabs exactly when clearing them, keeping the
    /// tab it shows with the rest of its split, then archives a tab: never for
    /// a lone open tab, and for a Start Page beside a listed tab, which the
    /// clear takes away too. A window showing a split publishes its deck.
    [Fact]
    public void ClearOtherTabsIsOfferedExactlyWhenClearingThemArchivesATab() {
        var lone = new BatchSpace();
        Assert.False(Offered(lone.Session, lone.Other, lone.Resident));
        var batch = new BatchSpace();
        Assert.True(Offered(batch.Session, batch.Space, batch.Open));
        Assert.True(Offered(batch.Session, batch.Space, batch.Left, deck: [batch.Right, batch.Left]));
        Assert.True(Offered(batch.Session, batch.Space, batch.Pinned));
        Assert.True(Offered(batch.Session, batch.Space, batch.Saved));

        var startPage = Guid.NewGuid();
        var other = batch.Session["spaces"]![1]!;
        var blank = other["tabs"]![0]!.DeepClone().AsObject();
        blank["id"] = SwiftId(startPage);
        blank["url"] = null;
        other["tabs"]!.AsArray().Add(blank);
        Assert.True(Offered(batch.Session, batch.Other, batch.Resident));
        Assert.True(Offered(batch.Session, batch.Other, startPage));

        var folderScene = new BatchSpace();
        var scene = folderScene.Session["spaces"]![0]!;
        var sceneTabs = scene["tabs"]!.AsArray();
        var pinned = sceneTabs.Single(tab => JsonNode.DeepEquals(tab!["id"], SwiftId(folderScene.Pinned)))!.DeepClone();
        var filed = sceneTabs.Single(tab => JsonNode.DeepEquals(tab!["id"], SwiftId(folderScene.Filed)))!.DeepClone();
        scene["tabs"] = new JsonArray(pinned, blank.DeepClone());
        Assert.Equal((false, 0), FolderScene());
        scene["tabs"]!.AsArray().Add(filed);
        Assert.Equal((true, 1), FolderScene());

        (bool CanClearOthers, int CurrentTabCount) FolderScene() {
            using var device = new TestDevice(folderScene.Session.DeepClone());
            var window = device.Open(folderScene.Space, (folderScene.Space, folderScene.Pinned));
            var cards = device.Shown(window).Cards.Single(candidate => candidate.SpaceId == folderScene.Space);
            var current = device.Authority.Current.KnownSpace(folderScene.Space).Sidebar.Lists
                .Single(list => list.Section == TabPlacement.Current && list.FolderId is null);
            Assert.Equal(folderScene.OpenFolder, Assert.Single(current.Rows).Id);
            return (cards.CanClearOthers, current.TabCount);
        }

        // What the window offers, which must be what the clear then does: take
        // a tab away, archived or, for a Start Page, gone.
        static bool Offered(JsonNode session, Guid space, Guid shown, Guid[]? deck = null) {
            using var device = new TestDevice(session.DeepClone());
            var window = device.Open(space, (space, shown));
            var cards = device.Shown(window).Cards.Single(candidate => candidate.SpaceId == space);
            Assert.Equal(deck ?? [], cards.FocusedDeck);
            bool offered = cards.CanClearOthers;
            Guid[] before = [.. device.Authority.Current.KnownSpace(space).Tabs.Select(tab => tab.Id)];
            try {
                device.Send(new ClearCurrentTabs(device.Workspace, window, space, Guid.NewGuid(), KeepsShownTab: true));
            } catch (Rejected refused) {
                Assert.IsType<NoCurrentTabs>(refused.Rejection);
            }
            Assert.Equal(before.Except(device.Authority.Current.KnownSpace(space).Tabs.Select(tab => tab.Id)).Any(), offered);
            return offered;
        }
    }

    /// A split's compact deck draws its first three members with the shown one
    /// on top, taking the third place when it is not among them.
    [Theory]
    [InlineData("AB", 'A', "BA")]
    [InlineData("AB", 'B', "AB")]
    [InlineData("ABC", 'A', "BCA")]
    [InlineData("ABC", 'B', "ACB")]
    [InlineData("ABC", 'C', "ABC")]
    [InlineData("ABCD", 'A', "BCA")]
    [InlineData("ABCD", 'B', "ACB")]
    [InlineData("ABCD", 'C', "ABC")]
    [InlineData("ABCD", 'D', "ABD")]
    public void ASplitsDeckDrawsTheShownMemberOnTop(string members, char focused, string deck) {
        var ids = "ABCD".ToDictionary(name => name, _ => Guid.NewGuid());
        Assert.Equal(deck.Select(name => ids[name]), ShownCards.Decked([.. members.Select(name => ids[name])], ids[focused]));
    }
}
