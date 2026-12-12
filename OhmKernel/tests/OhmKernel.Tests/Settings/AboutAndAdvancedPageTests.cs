using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The About and Advanced pages the core describes: which groups and rows each
/// platform offers in order, what Feature Flags carries and needs, and the
/// platform actions each support link and Setup action requests.
public sealed partial class BrowserContractsTests {
    #region Actions - About Rows Each Platform Offers

    [Fact]
    public void MacAboutPageOffersTheMacsRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var about = SettingsPage(device, SettingsDestination.About);

        AssertLayout([
            (SettingsSection.AppIdentity, [SettingsItem.AppIdentity]),
            (SettingsSection.SoftwareUpdates, [SettingsItem.SoftwareUpdates]),
            (SettingsSection.ReleaseNotes, [SettingsItem.ReleaseNotes]),
            (SettingsSection.CommunityAndSupport,
                [SettingsItem.ShareFeedback, SettingsItem.ReportIssue, SettingsItem.ViewRoadmap])
        ], about);
        Assert.Equal(new SettingsSurfaceControl(SettingsSurface.AppIdentity), Row(about, SettingsItem.AppIdentity).Control);
        Assert.Equal(new SettingsSurfaceControl(SettingsSurface.SoftwareUpdates),
            Row(about, SettingsItem.SoftwareUpdates).Control);
        Assert.Equal(new SettingsSurfaceControl(SettingsSurface.ReleaseNotes), Row(about, SettingsItem.ReleaseNotes).Control);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.GitHubIsPublic),
            Section(about, SettingsSection.CommunityAndSupport).Footer);
    }

    [Fact]
    public void IPhoneAndIPadAboutPageOffersTheirRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Mobile);
        var about = SettingsPage(device, SettingsDestination.About);

        AssertLayout([
            (SettingsSection.AppIdentity, [SettingsItem.AppIdentity]),
            (SettingsSection.ReleaseNotes, [SettingsItem.ReleaseNotes]),
            (SettingsSection.CommunityAndSupport,
                [SettingsItem.ShareFeedback, SettingsItem.ReportIssue, SettingsItem.ViewRoadmap])
        ], about);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.GitHubIsPublic),
            Section(about, SettingsSection.CommunityAndSupport).Footer);
    }

    [Fact]
    public void WindowsAboutPageOffersOnlyTheRowsItsInterfaceHasBuilt() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var about = SettingsPage(device, SettingsDestination.About);

        AssertLayout([
            (SettingsSection.AppIdentity, [SettingsItem.AppIdentity]),
            (SettingsSection.SoftwareUpdates, [SettingsItem.SoftwareUpdates]),
            (SettingsSection.ReleaseNotes, [SettingsItem.ReleaseNotes]),
            (SettingsSection.CommunityAndSupport,
                [SettingsItem.ShareFeedback, SettingsItem.ReportIssue, SettingsItem.ViewRoadmap])
        ], about);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.GitHubIsPublic),
            Section(about, SettingsSection.CommunityAndSupport).Footer);
    }

    #endregion

    #region Actions - Advanced Rows Each Platform Offers

    [Fact]
    public void MacAdvancedPageOffersTheMacsRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var advanced = SettingsPage(device, SettingsDestination.Advanced);

        AssertLayout([
            (SettingsSection.Setup,
                [SettingsItem.RerunOnboarding, SettingsItem.ReviewAndCustomizeSetup, SettingsItem.ImportFromAnotherBrowser]),
            (SettingsSection.FeatureFlags, [SettingsItem.FeatureFlags]),
            (SettingsSection.ImportAndExport, [SettingsItem.DataPortability])
        ], advanced);
        Assert.Null(Section(advanced, SettingsSection.FeatureFlags).Title);
        Assert.Equal(new SettingsDestinationControl(SettingsDestination.FeatureFlags),
            Row(advanced, SettingsItem.FeatureFlags).Control);
        Assert.Equal(new SettingsSurfaceControl(SettingsSurface.DataPortability),
            Row(advanced, SettingsItem.DataPortability).Control);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.DataPortabilityExclusions),
            Section(advanced, SettingsSection.ImportAndExport).Footer);
    }

    [Fact]
    public void IPhoneAndIPadAdvancedPageOffersTheirRowsInOrder() {
        using var device = SettingsDevice(DevicePlatform.Mobile);
        var advanced = SettingsPage(device, SettingsDestination.Advanced);

        AssertLayout([
            (SettingsSection.Setup, [SettingsItem.RerunOnboarding]),
            (SettingsSection.ImportAndExport, [SettingsItem.DataPortability])
        ], advanced);
        Assert.Equal(new SettingsFootnoteText(SettingsFootnote.DataPortabilityExclusions),
            Section(advanced, SettingsSection.ImportAndExport).Footer);
    }

    [Fact]
    public void WindowsAdvancedPageOffersOnlyTheRowsItsInterfaceHasBuilt() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var advanced = SettingsPage(device, SettingsDestination.Advanced);

        AssertLayout([
            (SettingsSection.Setup,
                [SettingsItem.RerunOnboarding, SettingsItem.ReviewAndCustomizeSetup, SettingsItem.ImportFromAnotherBrowser]),
            (SettingsSection.FeatureFlags, [SettingsItem.FeatureFlags]),
            (SettingsSection.ImportAndExport, [SettingsItem.DataPortability])
        ], advanced);
        Assert.Equal(new SettingsDestinationControl(SettingsDestination.FeatureFlags),
            Row(advanced, SettingsItem.FeatureFlags).Control);
    }

    [Fact]
    public void FeatureFlagsRowIsAbsentWhenNoEngineOffersFeatureFlags() {
        using var device = SettingsDevice(DevicePlatform.Windows, capabilities: []);
        var advanced = SettingsPage(device, SettingsDestination.Advanced);

        AssertLayout([
            (SettingsSection.Setup,
                [SettingsItem.RerunOnboarding, SettingsItem.ReviewAndCustomizeSetup, SettingsItem.ImportFromAnotherBrowser]),
            (SettingsSection.ImportAndExport, [SettingsItem.DataPortability])
        ], advanced);
        Assert.DoesNotContain(advanced.Sections, section => section.Section == SettingsSection.FeatureFlags);
    }

    #endregion

    #region Actions - Support Links and Setup Actions

    [Fact]
    public void EachSupportLinkActionAsksTheWindowInUseToOpenItsCoreAddress() {
        using var device = SettingsDevice(DevicePlatform.Windows);
        var about = SettingsPage(device, SettingsDestination.About);

        foreach (var (item, link) in new[] {
            (SettingsItem.ShareFeedback, SupportLink.Feedback),
            (SettingsItem.ReportIssue, SupportLink.Issues),
            (SettingsItem.ViewRoadmap, SupportLink.Roadmap)
        }) {
            var control = Assert.IsType<SettingsLinkControl>(Row(about, item).Control);

            var changes = device.Send(Assert.IsType<SettingsImmediateCommit>(control.Open).Intent);

            var requested = Assert.Single(changes.OfType<PlatformActionRequested>());
            Assert.Equal(new PlatformActionRequested(WindowId: null, new OpenWebLink(link.Url)), requested);
        }

        Assert.Equal("https://github.com/0xCUB3/Ohm/discussions", SupportLink.Feedback.Url);
        Assert.Equal("https://github.com/0xCUB3/Ohm/issues/new/choose", SupportLink.Issues.Url);
        Assert.NotEqual(SupportLink.Feedback.Url, SupportLink.Issues.Url);
        Assert.Equal("https://github.com/0xCUB3/ohm/issues", SupportLink.Roadmap.Url);
    }

    [Fact]
    public void EachSetupActionAsksTheWindowInUseToPresentItsSetupEntry() {
        using var device = SettingsDevice(DevicePlatform.Desktop);
        var advanced = SettingsPage(device, SettingsDestination.Advanced);

        foreach (var (item, entry) in new[] {
            (SettingsItem.RerunOnboarding, SetupEntry.Rerun),
            (SettingsItem.ReviewAndCustomizeSetup, SetupEntry.ManualSetup),
            (SettingsItem.ImportFromAnotherBrowser, SetupEntry.ImportBrowser)
        }) {
            var control = Assert.IsType<SettingsActionControl>(Row(advanced, item).Control);
            Assert.Equal((null, false), (control.Symbol, control.IsDestructive));

            var changes = device.Send(Assert.IsType<SettingsImmediateCommit>(control.Action).Intent);

            var requested = Assert.Single(changes.OfType<PlatformActionRequested>());
            Assert.Equal(new PlatformActionRequested(WindowId: null, new PresentSetup(entry)), requested);
        }
    }

    #endregion
}
