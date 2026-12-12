using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed class ExtensionSidePanelTests {
    #region Actions - Focus

    [Theory]
    [InlineData(true, SidePanelScope.Window, SidePanelScope.Window, true)]
    [InlineData(false, SidePanelScope.Window, SidePanelScope.Window, false)]
    [InlineData(true, SidePanelScope.Window, SidePanelScope.Tab, false)]
    [InlineData(true, SidePanelScope.Tab, SidePanelScope.Window, false)]
    [InlineData(true, SidePanelScope.Window, SidePanelScope.Unavailable, false)]
    public void OnlyGlobalPanelsCanFollowFocusWithinTheirProfile(bool sameProfile,
        SidePanelScope opening, SidePanelScope focused, bool follows) {
        var profile = Guid.NewGuid();
        var other = sameProfile ? profile : Guid.NewGuid();
        Assert.Equal(follows, new StandaloneAnswers().Query(new SharesExtensionSidePanel(profile, other, opening, focused)));
    }

    #endregion
}
