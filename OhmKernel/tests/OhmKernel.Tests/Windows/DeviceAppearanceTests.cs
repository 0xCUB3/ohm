using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// How Ohm looks is device state: the device store keeps it, never syncs it,
/// holds each number to its range, and puts a Look and Feel group back without
/// touching the rest.
public sealed partial class BrowserContractsTests {
    private static DeviceAppearance Appearance(IReadOnlyList<Change> changes) =>
        Assert.Single(changes.OfType<DeviceAppearanceChanged>()).Appearance;

    [Fact]
    public void AppearanceChangesNeverSyncAndSurviveARelaunch() {
        using var directory = new StorageDirectory();
        DeviceAppearance edited;
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            var sync = app.StoredSync!;
            sync.Flush();
            app.Drain();
            var staged = sync.Snapshot;

            var size = app.Send(new SetAppearanceNumber(AppearanceNumber.TabSize, 1.3));
            var delay = app.Send(new SetAppearanceNumber(AppearanceNumber.SidebarRevealDelay, 333));
            var layout = app.Send(new ChoosePinLayout(PinLayout.OnePerRow));
            bool sidebarOnRight = !AppearanceSwitch.SidebarOnRight.Standard;
            var side = app.Send(new SetAppearanceSwitch(AppearanceSwitch.SidebarOnRight, IsOn: sidebarOnRight));
            edited = Appearance(side);
            List<Change> changes = [.. size, .. delay, .. layout, .. side, .. app.Drain()];

            // Nothing about how this device looks reaches the sync journal.
            sync.Flush();
            Assert.Same(staged, sync.Snapshot);
            Assert.DoesNotContain(changes, change => change is SyncJournalChanged);
        }

        var (relaunched, _, _) = DeviceApp(directory);
        using var relaunchedDisposal = relaunched;
        Assert.Equal(DeviceAppearance.Default with {
            TabSize = 1.3,
            SidebarRevealDelay = 330,
            PinLayout = PinLayout.OnePerRow,
            SidebarOnRight = !AppearanceSwitch.SidebarOnRight.Standard
        }, edited);
        Assert.Equal(edited, relaunched.Device.Appearance);
    }

    [Fact]
    public void AnAppearanceNumberIsHeldToItsRangeAndStep() {
        using var app = new OhmApp();
        double Set(AppearanceNumber number, double value) => number.Value(Appearance(app.Send(new SetAppearanceNumber(number, value))));

        Assert.Equal(1.3, Set(AppearanceNumber.TabSize, 1.26));
        Assert.Equal(1.4, Set(AppearanceNumber.TabSize, 9));
        Assert.Equal(1, Set(AppearanceNumber.TabSize, double.NaN));
        Assert.Equal(0.3, Set(AppearanceNumber.SpaceIconScale, 0.31));
        Assert.Equal(1.05, Set(AppearanceNumber.SpaceIconScale, 1.04));
        Assert.Equal(330, Set(AppearanceNumber.SidebarRevealDelay, 325));
        Assert.Equal(1, Set(AppearanceNumber.SidebarRevealWidth, -4));
        Assert.Equal(0.8, Set(AppearanceNumber.PeekSize, 0.5));
        // A number with no step keeps any value within its range.
        Assert.Equal(7.25, Set(AppearanceNumber.WindowBorderWidth, 7.25));
    }

    [Fact]
    public void EveryAppearanceNumberAndSwitchKeepsItsOwnValue() {
        using var app = new OhmApp();
        foreach (var number in AppearanceNumber.All) {
            double value = number.Standard == number.Maximum ? number.Minimum : number.Maximum;
            var appearance = Appearance(app.Send(new SetAppearanceNumber(number, value)));
            Assert.Equal(DeviceAppearance.Default, number.Setting(appearance, number.Standard));
            Assert.Equal(value, number.Value(appearance));
            app.Send(new SetAppearanceNumber(number, number.Standard));
        }
        foreach (var choice in AppearanceSwitch.All) {
            var appearance = Appearance(app.Send(new SetAppearanceSwitch(choice, !choice.Standard)));
            Assert.Equal(DeviceAppearance.Default, choice.Setting(appearance, choice.Standard));
            Assert.Equal(!choice.Standard, choice.IsOn(appearance));
            app.Send(new SetAppearanceSwitch(choice, choice.Standard));
        }
    }

    [Fact]
    public void ResettingTheAppearanceLeavesTheChoicesOtherSettingsOffer() {
        using var directory = new StorageDirectory();
        var (app, _, _) = DeviceApp(directory);
        using var disposal = app;
        foreach (var number in AppearanceNumber.All)
            app.Send(new SetAppearanceNumber(number, number.Standard == number.Maximum ? number.Minimum : number.Maximum));
        foreach (var choice in AppearanceSwitch.All)
            app.Send(new SetAppearanceSwitch(choice, !choice.Standard));
        app.Send(new ChooseAppearanceMode(AppearanceMode.Dark));
        app.Send(new ChoosePinLayout(PinLayout.UpToFour));
        var changed = app.Device.Appearance;

        Assert.Equal(DeviceAppearance.Default with {
            PeekSize = changed.PeekSize,
            PeekOpenLength = changed.PeekOpenLength,
            ShowsPictureInPictureBorder = changed.ShowsPictureInPictureBorder,
            UsesSquarePictureInPictureCorners = changed.UsesSquarePictureInPictureCorners,
            AllowsFloatingSidebar = changed.AllowsFloatingSidebar
        }, Appearance(app.Send(new ResetDeviceAppearance())));
    }

    [Fact]
    public void ResolvedTabContentScaleAndPinSpacingFollowTabSizeAndSidebarSpacing() {
        var standard = DeviceAppearance.Default;
        Assert.Equal(1, standard.TabContentScale);
        Assert.Equal(8, standard.PinSpacing);

        var large = standard with { TabSize = 1.4, SidebarSpacing = SidebarSpacing.Relaxed };
        Assert.Equal(1.2, large.TabContentScale, precision: 9);
        Assert.Equal(16.8, large.PinSpacing, precision: 9);

        var dense = standard with { TabSize = 0.6, SidebarSpacing = SidebarSpacing.None };
        Assert.Equal(0.8, dense.TabContentScale, precision: 9);
        Assert.Equal(2, dense.PinSpacing, precision: 9);
    }
}
