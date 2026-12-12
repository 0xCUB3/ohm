using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    [Fact]
    public void WindowsPrivateWorkspaceReplacementRetriesRefusedErasureAndClosesEveryPage() {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        var binding = new RecordingEngine();
        var engine = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true), binding.Run);

        var frame = Guid.NewGuid();
        var first = Assert.Single(app.Send(new OpenPrivateWindowWorkspace(frame)).OfType<WorkspaceOpened>());
        var space = Assert.Single(first.Session.Spaces);
        app.Send(new OpenWindow(frame, first.WorkspaceId, Saved: false, null, null, [], RestoresTabs: true));
        Assert.Empty(app.Query(new CatchUp()).Changes.OfType<WorkspaceOpened>());
        Assert.Equal(first, Assert.Single(app.Query(new CatchUp(first.WorkspaceId)).Changes.OfType<WorkspaceOpened>()));
        app.Send(new CreateSpace(first.WorkspaceId, frame, Guid.NewGuid()));
        var untouched = app.Workspace(first.WorkspaceId).Current.Spaces[1].ProfileId;
        var quick = Guid.NewGuid();
        app.Send(new OpenQuickWindowPage(quick, first.WorkspaceId, space.Id, frame));
        app.Report(engine, new PageCreated(quick));
        Assert.Equal(first.WorkspaceId, Assert.Single(app.Send(new OpenPrivateWindowWorkspace(frame))
            .OfType<WorkspaceOpened>()).WorkspaceId);

        // The frame disappeared without acknowledging close. One profile's
        // erasure is refused, but the second profile and all pages still go.
        var replacement = Guid.NewGuid();
        var changes = app.Send(new OpenPrivateWindowWorkspace(replacement));
        var next = Assert.Single(changes.OfType<WorkspaceOpened>());
        Assert.Contains(new PageRemoved(quick), changes);
        Assert.Contains(new ClosePage(quick, KeepsState: false), binding.Commands);
        Assert.Contains(new WindowClosed(frame), changes);
        Assert.False(app.Device.PublishedWindows.ContainsKey(frame));
        Assert.Contains(new WorkspaceClosed(first.WorkspaceId), changes);
        Assert.Empty(app.Query(new CatchUp(first.WorkspaceId)).Changes.OfType<WorkspaceOpened>());
        var nextSpace = Assert.Single(next.Session.Spaces);
        Assert.NotEqual(space.ProfileId, nextSpace.ProfileId);
        var erasures = binding.Commands.OfType<EraseProfileData>().ToArray();
        Assert.Equal(2, erasures.Length);
        foreach (var erase in erasures) {
            Assert.True(erase.Ephemeral);
            app.Report(engine, new DataErased(erase.ErasureId, Erased: erase.ProfileId == untouched));
        }

        // A delayed close from the old frame cannot end its replacement.
        app.Send(new ClosePrivateWindowWorkspace(frame));
        var retry = Assert.Single(binding.Commands.OfType<EraseProfileData>().Skip(erasures.Length));
        Assert.Equal(space.ProfileId, retry.ProfileId);
        app.Report(engine, new DataErased(retry.ErasureId, Erased: true));
        Assert.NotNull(app.Device.Attached(next.WorkspaceId));
        Assert.Contains(new WorkspaceClosed(next.WorkspaceId), app.Send(new ClosePrivateWindowWorkspace(replacement)));
    }
}
