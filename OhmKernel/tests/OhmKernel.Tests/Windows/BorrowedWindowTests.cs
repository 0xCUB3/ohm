using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    [Fact]
    public void BlankWindowReloadsItsWorkspaceAndCountsAlongsidePrivateBrowsing() {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        var ownerId = TestWorkspaces.Open(app, SavedSession().Document["session"]!);
        var space = app.Workspace(ownerId).Current.Spaces[0];
        var frame = Guid.NewGuid();
        var open = new OpenBorrowedWindow(frame, ownerId, space.Id, space.ProfileId);
        var workspaceId = TestWorkspaces.Opened(app.Send(open));
        Assert.True(app.Query(new WindowCloseQuits(frame)));
        var tab = Guid.NewGuid();
        app.Send(new OpenTab(workspaceId, frame, space.Id, tab, new TabContent("https://example.org/", null, "Borrowed"),
            TabPlacement.Current, null, true));

        var reloaded = app.Send(open);
        var reopened = Assert.Single(reloaded.OfType<WorkspaceOpened>());
        Assert.Equal(workspaceId, reopened.WorkspaceId);
        Assert.Contains(reopened.Session.Spaces[0].Tabs, item => item.Id == tab);
        Assert.Equal(frame, Assert.Single(reloaded.OfType<WindowChanged>()).Window.Id);

        var privateFrame = Guid.NewGuid();
        var privateId = TestWorkspaces.Opened(app.Send(new OpenPrivateWindowWorkspace(privateFrame)));
        app.Send(new OpenWindow(privateFrame, privateId, Saved: false, null, null, [], RestoresTabs: true));
        Assert.False(app.Query(new WindowCloseQuits(frame)));
        Assert.False(app.Query(new WindowCloseQuits(privateFrame)));
        Assert.Empty(app.Send(new CloseBorrowedWindow(privateFrame)).OfType<WorkspaceClosed>());

        var closed = app.Send(new CloseBorrowedWindow(frame));
        Assert.Contains(new WindowClosed(frame), closed);
        Assert.Contains(new WorkspaceClosed(workspaceId), closed);
        Assert.True(app.Query(new WindowCloseQuits(privateFrame)));
        Assert.DoesNotContain(app.Workspace(ownerId).Current.Spaces[0].Tabs, item => item.Id == tab);
    }

    [Fact]
    public void TabWindowDropMovesItsLivePageWithTheTab() {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        var binding = new RecordingEngine();
        var engine = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
            binding.Run);
        var owner = TestWorkspaces.Open(app, SavedSession().Document["session"]!);
        var space = app.Workspace(owner).Current.Spaces[0];
        var source = Guid.NewGuid();
        var destination = Guid.NewGuid();
        var tab = Guid.NewGuid();
        var page = Guid.NewGuid();
        app.Send(new OpenWindow(source, owner, Saved: false, null, space.Id, [], RestoresTabs: false));
        app.Send(new OpenTab(owner, source, space.Id, tab, new TabContent("https://example.org/", null, "Tab"),
            TabPlacement.Current, null, true));
        app.Send(new OpenPage(page, owner, space.Id, tab, source));
        app.Report(engine, new PageCreated(page));
        var borrowed = TestWorkspaces.Opened(app.Send(new OpenBorrowedWindow(destination, owner, space.Id, space.ProfileId)));

        var drop = new DropTabInWindow(owner, source, space.Id, space.ProfileId, tab, destination, page);
        Assert.Throws<Rejected>(() => app.Send(drop with { PageId = null }));
        Assert.Contains(app.Workspace(owner).Current.Spaces[0].Tabs, item => item.Id == tab);
        Assert.Equal(source, app.Pages.Hosted(page)?.WindowId);

        var moved = app.Send(drop);
        Assert.DoesNotContain(app.Workspace(owner).Current.Spaces[0].Tabs, item => item.Id == tab);
        Assert.Contains(app.Workspace(borrowed).Current.Spaces[0].Tabs, item => item.Id == tab);
        Assert.Contains(moved.OfType<PageChanged>(), change => change.Page.Id == page && change.Page.WindowId == destination
            && change.Page.WorkspaceId == borrowed && change.Page.TabId == tab);
    }

    [Theory]
    [InlineData(10, 0, false)]
    [InlineData(30, -25, false)]
    [InlineData(30, 0, true)]
    public void LinkPullOnlyCommitsBeyondItsOriginAndWhileNotReturning(double distance, double speed, bool opens) {
        using var app = new OhmApp();
        Assert.Equal(opens, app.Query(new ShouldOpenLinkPull(distance, 0, speed, 0)));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void RemovedTransientFrameDropsItsPagesAndLeavesTheBrowserAsTheLastWindow(bool isPrivate) {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        var binding = new RecordingEngine();
        var engine = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
            binding.Run);
        var ownerId = TestWorkspaces.Open(app, SavedSession().Document["session"]!);
        var space = app.Workspace(ownerId).Current.Spaces[0];
        var browser = Guid.NewGuid();
        app.Send(new OpenWindow(browser, ownerId, Saved: false, null, space.Id, [], RestoresTabs: false));
        var frame = Guid.NewGuid();
        var opened = isPrivate
            ? app.Send(new OpenPrivateWindowWorkspace(frame))
            : app.Send(new OpenBorrowedWindow(frame, ownerId, space.Id, space.ProfileId));
        var workspace = Assert.Single(opened.OfType<WorkspaceOpened>());
        var transientSpace = Assert.Single(workspace.Session.Spaces);
        if (isPrivate) app.Send(new OpenWindow(frame, workspace.WorkspaceId, Saved: false, null, null, [], RestoresTabs: false));
        var page = Guid.NewGuid();
        app.Send(new OpenPage(page, workspace.WorkspaceId, transientSpace.Id, null, frame));
        app.Report(engine, new PageCreated(page));
        Assert.False(app.Query(new WindowCloseQuits(browser)));

        var closed = app.TransientFrameRemoved(frame);
        Assert.Contains(new PageRemoved(page), closed);
        Assert.Contains(new WindowClosed(frame), closed);
        Assert.Contains(new WorkspaceClosed(workspace.WorkspaceId), closed);
        Assert.Null(app.Device.Attached(workspace.WorkspaceId));
        Assert.True(app.Query(new WindowCloseQuits(browser)));
        Assert.Empty(app.TransientFrameRemoved(frame).OfType<WorkspaceClosed>());
        Assert.NotNull(app.Device.Attached(ownerId));
    }
}
