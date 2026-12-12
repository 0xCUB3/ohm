using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Setup's walk as the core resolves it: which steps each platform takes,
/// how an import review reshapes the walk and its finishing move, Back from
/// the first step, Cancel on a rerun's welcome, and returning to Spaces when
/// an open Space leaves the draft.
public sealed partial class BrowserContractsTests {
    #region Actions - Setup Walk

    [Fact]
    public void WindowsOffersBringTabsBeforeSettingUpSpacesByHand() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Windows);
        var firstSpaceId = device.Authority.Current.Spaces[0].Id;

        var welcome = Flowing(device.Send(new StartSetup(device.Workspace, SetupEntry.FirstRun)));
        Assert.Equal(new SetupWelcomePlace(), welcome.Place);
        Assert.Equal(SetupWalkStep.Bring, welcome.Walk.Opening);
        Assert.Equal([SetupWalkStep.Bring, SetupWalkStep.YourSpace, SetupWalkStep.Spaces, SetupWalkStep.Home],
            welcome.Walk.Chips.Select(chip => chip.Step));
        Assert.Null(welcome.Walk.Leading);

        var bring = Flowing(device.Send(Assert.IsType<SetupGoMove>(welcome.Walk.Forward.Move).Show));
        Assert.Equal(new SetupStepPlace(SetupWalkStep.Bring), bring.Place);

        var yourSpace = Flowing(device.Send(Assert.IsType<SetupGoMove>(bring.Walk.Forward.Move).Show));
        Assert.Equal(new SetupStepPlace(SetupWalkStep.YourSpace), yourSpace.Place);
        Assert.False(yourSpace.CameBack);
        Assert.Equal(firstSpaceId, yourSpace.Walk.EditedSpaceId);

        var spaces = Flowing(device.Send(Assert.IsType<SetupGoMove>(yourSpace.Walk.Forward.Move).Show));
        Assert.Equal(new SetupStepPlace(SetupWalkStep.Spaces), spaces.Place);
        Assert.False(spaces.CameBack);
        Assert.Null(spaces.Walk.EditedSpaceId);

        var home = Flowing(device.Send(Assert.IsType<SetupGoMove>(spaces.Walk.Forward.Move).Show));
        Assert.Equal(new SetupStepPlace(SetupWalkStep.Home), home.Place);
        Assert.False(home.CameBack);
        Assert.Equal(SetupButton.StartBrowsing, home.Walk.Forward.Button);
        Assert.Equal(new SetupFinishMove(ImportsFirst: false), home.Walk.Forward.Move);
    }

    [Fact]
    public void ImportReviewDropsTheYourSpaceChipAndKeepsItsPageOpen() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Desktop);
        device.Send(new StartSetup(device.Workspace, SetupEntry.FirstRun));
        device.Send(new OfferImportSources([ImportSource.Arc]));
        device.Send(new ToggleImportSource(ImportSource.Arc));
        device.Send(new ContinueImport());
        var onYourSpace = Flowing(device.Send(new ShowSetupPlace(new SetupStepPlace(SetupWalkStep.YourSpace))));
        Assert.Equal(new SetupStepPlace(SetupWalkStep.YourSpace), onYourSpace.Place);
        Assert.NotNull(onYourSpace.Walk.EditedSpaceId);

        var reviewed = Flowing(device.Send(new ReviewImport(ImportSource.Arc,
            ReadSpaces(ImportedSpace("Work", ImportedTab("https://work.example/"))), [])));

        Assert.Equal([SetupWalkStep.Bring, SetupWalkStep.Spaces, SetupWalkStep.Home],
            reviewed.Walk.Chips.Select(chip => chip.Step));
        Assert.Equal(onYourSpace.Place, reviewed.Place);
        Assert.Equal(onYourSpace.Walk.EditedSpaceId, reviewed.Walk.EditedSpaceId);
        Assert.Equal(new SetupGoMove(new ShowSetupPlace(new SetupStepPlace(SetupWalkStep.Bring))), reviewed.Walk.Leading?.Move);
        var spaces = Flowing(device.Send(Assert.IsType<SetupGoMove>(reviewed.Walk.Forward.Move).Show));
        Assert.Equal(new SetupStepPlace(SetupWalkStep.Spaces), spaces.Place);
        Assert.False(spaces.CameBack);

        var bring = Flowing(device.Send(Assert.IsType<SetupGoMove>(spaces.Walk.Leading?.Move).Show));
        Assert.Equal(new SetupStepPlace(SetupWalkStep.Bring), bring.Place);
        Assert.True(bring.CameBack);
        Assert.DoesNotContain(bring.Walk.Chips, chip => chip.Step == SetupWalkStep.YourSpace);
        Assert.Equal(spaces.Place, Flowing(device.Send(Assert.IsType<SetupGoMove>(bring.Walk.Forward.Move).Show)).Place);
    }

    [Fact]
    public void ImportReviewLeavesOutPasswordsWhenTheDeviceDoesNotSupportAutofill() {
        using var device = new TestDevice(SavedSession().Document["session"]!, platform: DevicePlatform.Windows);
        device.Send(new StartSetup(device.Workspace, SetupEntry.ImportBrowser));
        device.Send(new OfferImportSources([ImportSource.Chrome]));
        device.Send(new ToggleImportSource(ImportSource.Chrome));
        device.Send(new ContinueImport());
        var reviewed = Flowing(device.Send(new ReviewImport(ImportSource.Chrome,
            ReadSpaces(ImportedSpace("Fixture", ImportedTab("https://fixture.example/"))), [new("Fixture", "fixture.example")])));

        Assert.Equal(0, Assert.IsType<SetupImportReview>(reviewed.Review).IncludedPasswordCount);
    }

    [Fact]
    public void BackFromTheFirstStepLeadsToTheWelcome() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Desktop);
        var welcome = Flowing(device.Send(new StartSetup(device.Workspace, SetupEntry.FirstRun)));

        var first = Flowing(device.Send(Assert.IsType<SetupGoMove>(welcome.Walk.Forward.Move).Show));
        Assert.Equal(new SetupStepPlace(SetupWalkStep.Bring), first.Place);
        Assert.NotNull(first.Walk.Leading);
        var leading = first.Walk.Leading!;
        Assert.Equal(SetupButton.Back, leading.Button);
        Assert.True(leading.IsEnabled);

        var back = Flowing(device.Send(Assert.IsType<SetupGoMove>(leading.Move).Show));
        Assert.Equal(new SetupWelcomePlace(), back.Place);
        Assert.True(back.CameBack);
    }

    [Fact]
    public void LastStepForwardFinishesAndImportsFirstOnlyWithAReview() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Desktop);
        device.Send(new StartSetup(device.Workspace, SetupEntry.FirstRun));

        var home = Flowing(device.Send(new ShowSetupPlace(new SetupStepPlace(SetupWalkStep.Home))));
        Assert.Equal(new SetupOfferedButton(SetupButton.StartBrowsing, IsEnabled: true, new SetupFinishMove(ImportsFirst: false)),
            home.Walk.Forward);

        device.Send(new OfferImportSources([ImportSource.Arc]));
        device.Send(new ToggleImportSource(ImportSource.Arc));
        var reading = Flowing(device.Send(new ContinueImport()));
        Assert.Equal(new SetupOfferedButton(SetupButton.StartBrowsing, IsEnabled: false, new SetupFinishMove(ImportsFirst: false)),
            reading.Walk.Forward);

        var work = ImportedSpace("Work", ImportedTab("https://work.example/"));
        var reviewed = Flowing(device.Send(new ReviewImport(ImportSource.Arc, ReadSpaces(work), [])));
        Assert.Equal(new SetupOfferedButton(SetupButton.StartBrowsing, IsEnabled: true, new SetupFinishMove(ImportsFirst: true)),
            reviewed.Walk.Forward);

        var excluded = Flowing(device.Send(new IncludeImportSpace(SpaceId(work), Included: false)));
        Assert.Equal(new SetupOfferedButton(SetupButton.StartBrowsing, IsEnabled: true, new SetupFinishMove(ImportsFirst: false)),
            excluded.Walk.Forward);
    }

    [Fact]
    public void RerunsWelcomeOffersCancelOnWindowsOnly() {
        var session = SavedSession().Document["session"]!;

        using (var windows = new TestDevice(session, platform: DevicePlatform.Windows)) {
            var flow = Flowing(windows.Send(new StartSetup(windows.Workspace, SetupEntry.Rerun)));
            Assert.Equal(new SetupWelcomePlace(), flow.Place);
            Assert.Equal(new SetupOfferedButton(SetupButton.Cancel, IsEnabled: true, new SetupLeaveMove()), flow.Walk.Leading);
        }

        using (var mac = new TestDevice(session, platform: DevicePlatform.Desktop)) {
            var flow = Flowing(mac.Send(new StartSetup(mac.Workspace, SetupEntry.Rerun)));
            Assert.Equal(new SetupWelcomePlace(), flow.Place);
            Assert.Null(flow.Walk.Leading);
        }

        using (var mobile = new TestDevice(session, platform: DevicePlatform.Mobile)) {
            var flow = Flowing(mobile.Send(new StartSetup(mobile.Workspace, SetupEntry.Rerun)));
            Assert.Equal(new SetupWelcomePlace(), flow.Place);
            Assert.Null(flow.Walk.Leading);
        }
    }

    [Fact]
    public void RemovingTheOpenSpaceReturnsToSpaces() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Desktop);
        device.Send(new StartSetup(device.Workspace, SetupEntry.ManualSetup));

        var added = device.Send(new AddSetupSpace()).OfType<SetupDraftChanged>().Single().Draft!;
        var spaceId = added.Spaces.Single(space => space.IsNew).SpaceId;

        var editing = Flowing(device.Send(new ShowSetupPlace(new SetupSpacePlace(spaceId))));
        Assert.Equal(new SetupSpacePlace(spaceId), editing.Place);
        Assert.Equal(spaceId, editing.Walk.EditedSpaceId);

        var removed = device.Send(new RemoveSetupSpace(spaceId));
        var returned = Flowing(removed);
        Assert.Equal(new SetupStepPlace(SetupWalkStep.Spaces), returned.Place);
        Assert.Null(returned.Walk.EditedSpaceId);
    }

    #endregion
}
