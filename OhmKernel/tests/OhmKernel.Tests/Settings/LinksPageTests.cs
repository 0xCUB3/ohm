using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The Links page the core describes: which groups and rows each platform
/// offers in order, the slider's range, step and readouts, what committing a
/// number does, how a slider's row resets to its standard, and the sample
/// Peek's request.
public sealed partial class BrowserContractsTests {
    #region Actions - Links Rows Each Platform Offers

    [Fact]
    public void MacLinksPageOffersTheMacsRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        ChooseSpaceForLinks(device);

        var links = SettingsPage(device, SettingsDestination.Links);
        AssertLayout([
            (SettingsSection.ExternalLinks, [SettingsItem.ExternalLinkDestination, SettingsItem.ExternalLinkSpace]),
            (SettingsSection.QuickWindow, [SettingsItem.QuickWindowArchivePolicy, SettingsItem.RemembersSpaceBySite]),
            (SettingsSection.Peek, [
                SettingsItem.OpensPeekAutomatically, SettingsItem.PeekModifier, SettingsItem.DragsLinksToPeek,
                SettingsItem.DimsPageBehindPeek, SettingsItem.PeekSize, SettingsItem.PeekOpenLength, SettingsItem.TestPeek
            ]),
            (SettingsSection.Routing, [SettingsItem.LinkRoutes])
        ], links);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.PeekClicksAndDrags), Section(links, SettingsSection.Peek).Footer);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.LinkRoutes), Section(links, SettingsSection.Routing).Footer);
        Assert.Equal(
            [.. LinkPeekModifier.All.Select(modifier => (SettingsText)new SettingsPeekModifierText(modifier))],
            Options(links, SettingsItem.PeekModifier).Select(option => option.Title));
    }

    [Fact]
    public void IPhoneAndIPadLinksPageOffersTheirRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Mobile);
        ChooseSpaceForLinks(device);

        var links = SettingsPage(device, SettingsDestination.Links);
        AssertLayout([
            (SettingsSection.ExternalLinks, [SettingsItem.ExternalLinkDestination, SettingsItem.ExternalLinkSpace]),
            (SettingsSection.QuickWindow, [SettingsItem.QuickWindowArchivePolicy, SettingsItem.RemembersSpaceBySite]),
            (SettingsSection.Peek, [SettingsItem.OpensPeekAutomatically, SettingsItem.PeekModifier, SettingsItem.PeekOpenLength]),
            (SettingsSection.Routing, [SettingsItem.LinkRoutes])
        ], links);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.PeekClicks), Section(links, SettingsSection.Peek).Footer);
    }

    [Fact]
    public void WindowsLinksPageOffersOnlyTheRowsItsInterfaceHasBuilt() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        ChooseSpaceForLinks(device);

        var links = SettingsPage(device, SettingsDestination.Links);
        AssertLayout([
            (SettingsSection.ExternalLinks, [SettingsItem.ExternalLinkDestination, SettingsItem.ExternalLinkSpace]),
            (SettingsSection.QuickWindow, [SettingsItem.QuickWindowArchivePolicy, SettingsItem.RemembersSpaceBySite]),
            (SettingsSection.Peek, [
                SettingsItem.OpensPeekAutomatically, SettingsItem.PeekModifier, SettingsItem.DragsLinksToPeek,
                SettingsItem.DimsPageBehindPeek, SettingsItem.PeekSize, SettingsItem.PeekOpenLength, SettingsItem.TestPeek
            ]),
            (SettingsSection.Routing, [SettingsItem.LinkRoutes])
        ], links);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.PeekClicksWithCtrl), Section(links, SettingsSection.Peek).Footer);
        Assert.Equal(
            [.. LinkPeekModifier.All.Select(modifier => (SettingsText)new SettingsPeekModifierKeyText(modifier))],
            Options(links, SettingsItem.PeekModifier).Select(option => option.Title));
    }

    #endregion

    #region Actions - Quick Windows

    [Theory]
    [InlineData("desktop")]
    [InlineData("windows")]
    public void APlatformWithQuickWindowsOffersEveryDestinationAndKeepsTheQuickWindowByDefault(string platformName) {
        var platform = DevicePlatform.Named(platformName)!;
        Assert.Same(ExternalLinkDestination.QuickWindow, ExternalLinkDestination.QuickWindow.OpeningOn(platform));

        // A device that never chose opens links from other apps in a Quick Window.
        using var device = SettingsDevice(platform);
        var offered = Options(SettingsPage(device, SettingsDestination.Links), SettingsItem.ExternalLinkDestination);
        Assert.Equal(
            [.. ExternalLinkDestination.All.Select(destination => (SettingsText)new SettingsExternalLinkDestinationText(destination))],
            offered.Select(option => option.Title));
        Assert.True(offered[0].IsSelected);
    }

    #endregion

    #region Actions - Numbers

    [Fact]
    public void ANumbersControlCarriesItsRangeStepAndReadouts() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var links = SettingsPage(device, SettingsDestination.Links);

        var size = Number(links, SettingsItem.PeekSize);
        Assert.Equal((1.0, 0.8, 1.0, (double?)null), (size.Value, size.Minimum, size.Maximum, size.Step));
        Assert.Equal(0.01, size.ReadoutInterval);
        Assert.Equal(21, size.Readouts.Count);
        Assert.Equal(Percent(0.8), size.Readouts[0]);
        Assert.Equal(Percent(0.87), size.Readouts[7]);
        Assert.Equal(Percent(1), size.Readouts[^1]);
        Assert.Equal(Percent(1), size.Readout);
        Assert.Equal(new SettingsAppearanceNumberTarget(AppearanceNumber.PeekSize), size.Target);

        var time = Number(links, SettingsItem.PeekOpenLength);
        Assert.Equal((240.0, 0.0, 800.0, (double?)10), (time.Value, time.Minimum, time.Maximum, time.Step));
        Assert.Equal(10, time.ReadoutInterval);
        Assert.Equal(81, time.Readouts.Count);
        Assert.Equal(new SettingsLabelText(SettingsLabel.Instant), time.Readouts[0]);
        Assert.Equal(new SettingsCountText(SettingsLabel.Milliseconds, 10), time.Readouts[1]);
        Assert.Equal(new SettingsCountText(SettingsLabel.Milliseconds, 240), time.Readouts[24]);
        Assert.Equal(new SettingsCountText(SettingsLabel.Milliseconds, 800), time.Readouts[^1]);
        Assert.Equal(new SettingsCountText(SettingsLabel.Milliseconds, 240), time.Readout);
    }

    [Fact]
    public void CommittingANumberHoldsItToTheNumbersRangeAndStep() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var time = Number(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekOpenLength);
        foreach (var (picked, held) in new[] { (247.0, 250.0), (245.0, 250.0), (-30.0, 0.0), (5000.0, 800.0), (double.NaN, 240.0) }) {
            device.Send(new SetSettingsNumber(time.Target, picked));
            Assert.Equal(held, Number(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekOpenLength).Value);
        }

        var size = Number(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekSize);
        device.Send(new SetSettingsNumber(size.Target, 0.5));
        Assert.Equal(0.8, Number(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekSize).Value);
        device.Send(new SetSettingsNumber(size.Target, 0.8734));
        Assert.Equal(0.8734, Number(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekSize).Value);
    }

    /// A slider's row offers no reset at its standard; moved off it, the row
    /// answers a reset that sets the standard again, after which it offers
    /// none.
    [Fact]
    public void ASlidersRowResetsToItsStandardOnlyOnceMovedOffIt() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var standard = Row(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekOpenLength);
        Assert.Null(standard.Reset);

        device.Send(new SetSettingsNumber(Assert.IsType<SettingsNumberControl>(standard.Control).Target, 500));
        var moved = Row(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekOpenLength);
        Assert.Equal(500.0, Assert.IsType<SettingsNumberControl>(moved.Control).Value);

        device.Send(Assert.IsType<SettingsImmediateCommit>(moved.Reset).Intent);
        var restored = Row(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekOpenLength);
        Assert.Equal(240.0, Assert.IsType<SettingsNumberControl>(restored.Control).Value);
        Assert.Null(restored.Reset);
    }

    /// A free slider's readout, looked up while it drags as a platform does,
    /// is the readout the core answers once the number is committed.
    [Fact]
    public void AFreeSlidersLookedUpReadoutIsTheReadoutTheCoreAnswersAfterTheCommit() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var size = Number(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekSize);
        // Both ends, of which the largest is also the standard, and three between.
        foreach (double position in new[] { 0.8, 1.0, 0.8349, 0.875, 0.93421 }) {
            int nearest = (int)Math.Round((position - size.Minimum) / size.ReadoutInterval, MidpointRounding.AwayFromZero);
            var lookedUp = size.Readouts[nearest];

            device.Send(new SetSettingsNumber(size.Target, position));

            var answered = Number(SettingsPage(device, SettingsDestination.Links), SettingsItem.PeekSize);
            Assert.Equal(position, answered.Value);
            Assert.Equal(lookedUp, answered.Readout);
        }
    }

    #endregion

    #region Actions - External link destination

    [Fact]
    public void MacOffersTheCurrentWindowSpaceUntilAnExternalLinkSpaceIsChosen() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var spaces = device.Authority.Current.Spaces;
        var first = spaces[0].Id;
        var second = spaces[1].Id;
        var window = device.Open(second);
        ChooseSpaceForLinks(device);
        var query = new SettingsPageContent(SettingsDestination.Links, device.Workspace, OperatingSystemFeature.All, window);

        var initial = Assert.Single(Options(device.Query(query), SettingsItem.ExternalLinkSpace), option => option.IsSelected);
        Assert.Equal(second, Assert.IsType<ChooseExternalLinkDestination>(
            Assert.IsType<SettingsImmediateCommit>(initial.Select).Intent).SpaceId);

        device.Send(new ChooseExternalLinkDestination(ExternalLinkDestination.ChosenSpace, first));
        var explicitChoice = Assert.Single(Options(device.Query(query), SettingsItem.ExternalLinkSpace), option => option.IsSelected);
        Assert.Equal(first, Assert.IsType<ChooseExternalLinkDestination>(
            Assert.IsType<SettingsImmediateCommit>(explicitChoice.Select).Intent).SpaceId);
    }

    #endregion

    #region Actions - Sample Peek

    [Fact]
    public void TheTestPeekActionAsksTheWindowInUseToPresentASamplePeek() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var test = Assert.IsType<SettingsActionControl>(Row(SettingsPage(device, SettingsDestination.Links), SettingsItem.TestPeek).Control);
        Assert.Equal(("rectangle.on.rectangle", false), (test.Symbol, test.IsDestructive));

        var changes = device.Send(Assert.IsType<SettingsImmediateCommit>(test.Action).Intent);

        var requested = Assert.Single(changes.OfType<PlatformActionRequested>());
        Assert.Equal(new PlatformActionRequested(WindowId: null, new PresentSamplePeek()), requested);
    }

    #endregion

    #region Actions - Links Fixtures

    /// Chooses the chosen-Space destination, so the Space row shows where it
    /// is offered.
    private static void ChooseSpaceForLinks(TestDevice device) =>
        device.Send(new ChooseExternalLinkDestination(ExternalLinkDestination.ChosenSpace, SpaceId: null));

    private static IReadOnlyList<SettingsOption> Options(SettingsPageContentAnswer page, SettingsItem item) =>
        Assert.IsType<SettingsMenuControl>(Row(page, item).Control).Options;

    private static SettingsNumberControl Number(SettingsPageContentAnswer page, SettingsItem item) =>
        Assert.IsType<SettingsNumberControl>(Row(page, item).Control);

    private static SettingsText Percent(double value) => new SettingsNumberText(value, NumberTextStyle.WholePercent);

    #endregion
}
