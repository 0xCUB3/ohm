using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Setup as the core walks a person through it: where each entry opens and
/// where Back and Next lead on each platform, the queue of browsers it imports
/// in turn, finishing, which applies the manual setup and opens the Getting
/// Started guide only in an unlocked first Space, and whether the device has
/// completed setup, which the device store adopts once and keeps.
public sealed partial class BrowserContractsTests {
    #region Actions - Setup Flow

    [Fact]
    public void CompletionIsAdoptedOnceAndKeptInTheDeviceStore() {
        using var directory = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        var configuration = new AppConfiguration(directory.Path, DevicePlatform.Desktop);
        Guid first = SpaceId(document["spaces"]![0]!);
        using (var app = new OhmApp(configuration)) {
            app.Send(Initialization(document));
            var workspace = TestWorkspaces.OpenStored(app).Workspace;
            Assert.Contains(new SetupCompletedChanged(false), app.Send(new AdoptSetupCompletion(Completed: false)));
            var fresh = Flowing(app.Send(new StartSetup(workspace, SetupEntry.FirstRun)));
            Assert.Equal((true, false), (fresh.OpensGuide, fresh.OpensOhmFromWelcome));
            var finished = app.Send(new FinishSetup(Guid.NewGuid()));
            Assert.Contains(new SetupCompletedChanged(true), finished);
            Assert.Contains(new SetupFinished(workspace, first), finished);
        }
        using (var app = new OhmApp(configuration)) {
            var workspace = TestWorkspaces.OpenStored(app).Workspace;
            // The store adopted once: what an installed release kept no longer counts.
            Assert.Contains(new SetupCompletedChanged(true), app.Send(new AdoptSetupCompletion(Completed: false)));
            var again = Flowing(app.Send(new StartSetup(workspace, SetupEntry.FirstRun)));
            Assert.Equal((false, true), (again.OpensGuide, again.OpensOhmFromWelcome));
            Assert.True(Flowing(app.Send(new StartSetup(workspace, SetupEntry.Rerun))).OpensGuide);
        }
        using var adopting = new StorageDirectory();
        using (var app = new OhmApp(new AppConfiguration(adopting.Path, DevicePlatform.Desktop))) {
            app.Send(Initialization(document));
            Assert.Contains(new SetupCompletedChanged(true), app.Send(new AdoptSetupCompletion(Completed: true)));
        }
        using var reopened = new OhmApp(new AppConfiguration(adopting.Path, DevicePlatform.Desktop));
        Assert.Contains(new SetupCompletedChanged(true), reopened.Send(new AdoptSetupCompletion(Completed: false)));
    }

    [Fact]
    public void StartingSetupForImportBeginsTheManualSetupDraft() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);

        var started = device.Send(new StartSetup(device.Workspace, SetupEntry.ImportBrowser));

        var draft = Assert.Single(started.OfType<SetupDraftChanged>()).Draft;
        Assert.NotNull(draft);
        Assert.Equal(device.Workspace, draft.WorkspaceId);
        Assert.Equal(device.Authority.Current.Spaces.Select(space => space.Id), draft.Spaces.Select(space => space.SpaceId));
    }

    [Fact]
    public void FinishingSetupFromTheWelcomeAppliesTheHeldManualSetup() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        int spacesBefore = device.Authority.Current.Spaces.Count;

        device.Send(new StartSetup(device.Workspace, SetupEntry.FirstRun));
        var added = device.Send(new AddSetupSpace()).OfType<SetupDraftChanged>().Single().Draft!;
        var createdId = added.Spaces.Single(space => space.IsNew).SpaceId;

        var finished = device.Send(new FinishSetup(window));

        Assert.Equal(spacesBefore + 1, device.Authority.Current.Spaces.Count);
        Assert.Contains(device.Authority.Current.Spaces, space => space.Id == createdId);
        Assert.Contains(new SetupDraftChanged(null), finished);
        Assert.Equal(new SetupSummary(IsImport: false, 0, 0, 1, 0), Flowing(finished).Summary);
    }

    #endregion
}
