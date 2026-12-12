using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// How Ohm looks is device state: the device store keeps it, carried once
/// from what a platform kept before, never syncs it, holds each number to its
/// range, and puts a Look and Feel group back without touching the rest.
public sealed partial class BrowserContractsTests {
    private static DeviceAppearance Appearance(IReadOnlyList<Change> changes) =>
        Assert.Single(changes.OfType<DeviceAppearanceChanged>()).Appearance;

    /// An appearance that differs from a new device's in every value.
    private static DeviceAppearance EveryAppearanceChoiceChanged() {
        var changed = AppearanceNumber.All.Aggregate(DeviceAppearance.Default,
            (appearance, number) => number.Setting(appearance, number.Standard == number.Maximum ? number.Minimum : number.Maximum));
        changed = AppearanceSwitch.All.Aggregate(changed, (appearance, choice) => choice.Setting(appearance, !choice.Standard));
        return changed with {
            Mode = AppearanceMode.Dark,
            SurfaceMaterial = SurfaceMaterial.UltraThick,
            SurfaceTone = SurfaceTone.System,
            AddressBarPlacement = AddressBarPlacement.Top,
            SidebarSpacing = SidebarSpacing.Relaxed,
            PinLayout = PinLayout.UpToFour,
            SpaceIcons = SpaceIconDisplay.Dots,
            SpaceIconSizing = SpaceIconSizing.Manual,
            Tabs = changed.Tabs with {
                Borders = TabBorderScope.AllTabs,
                SelectedTabStyle = SelectedTabStyle.Material,
                StatusStyle = TabStatusStyle.ReplaceIcon,
                Color = new BrandColor(0.2, 0.4, 0.6)
            },
            Address = changed.Address with { Display = AddressDisplay.SiteOnly, Color = new BrandColor(0.9, 0.1, 0.3, 0.5) }
        };
    }

    [Fact]
    public void TheAppearanceAPlatformKeptIsAdoptedOnceNeverSyncsAndSurvivesARelaunch() {
        using var directory = new StorageDirectory();
        var kept = EveryAppearanceChoiceChanged();
        DeviceAppearance edited;
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            var sync = app.StoredSync!;
            sync.Flush();
            app.Drain();
            var staged = sync.Snapshot;

            // What the platform kept is carried, its numbers held to their ranges.
            var legacy = kept with { TabSize = 9, SidebarRevealDelay = 333 };
            var adopted = app.Send(new AdoptDeviceAppearance(legacy));
            Assert.Equal(kept with { SidebarRevealDelay = 330 }, Appearance(adopted));
            // A later adoption carries nothing more and publishes what the store holds.
            var again = app.Send(new AdoptDeviceAppearance(DeviceAppearance.Default));
            Assert.Equal(kept with { SidebarRevealDelay = 330 }, Appearance(again));

            var layout = app.Send(new ChoosePinLayout(PinLayout.OnePerRow));
            var color = app.Send(new SetAppearanceColor(AppearanceColor.TabColor, Value: null));
            var side = app.Send(new SetAppearanceSwitch(AppearanceSwitch.SidebarOnRight, IsOn: false));
            edited = Appearance(side);
            List<Change> changes = [.. adopted, .. again, .. layout, .. color, .. side, .. app.Drain()];

            // Nothing about how this device looks reaches the sync journal.
            sync.Flush();
            Assert.Same(staged, sync.Snapshot);
            Assert.DoesNotContain(changes, change => change is SyncJournalChanged);
        }

        var (relaunched, _, _) = DeviceApp(directory);
        using var relaunchedDisposal = relaunched;
        Assert.Equal(kept with {
            SidebarRevealDelay = 330,
            PinLayout = PinLayout.OnePerRow,
            SidebarOnRight = false,
            Tabs = kept.Tabs with { Color = null }
        }, edited);
        Assert.Equal(edited, Appearance(relaunched.Send(new AdoptDeviceAppearance(kept))));
    }

    [Fact]
    public void AnAppearanceAdoptionWithNothingKeptRecordsItsMarkerAndADeviceWithoutAFileCarriesNothing() {
        using var directory = new StorageDirectory();
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            Assert.Equal(DeviceAppearance.Default, Appearance(app.Send(new AdoptDeviceAppearance(Legacy: null))));
        }
        {
            var (relaunched, _, _) = DeviceApp(directory);
            using var disposal = relaunched;
            Assert.Equal(DeviceAppearance.Default, Appearance(relaunched.Send(new AdoptDeviceAppearance(EveryAppearanceChoiceChanged()))));
        }

        using var memory = new OhmApp();
        Assert.Equal(DeviceAppearance.Default, Appearance(memory.Send(new AdoptDeviceAppearance(EveryAppearanceChoiceChanged()))));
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
    public void ResettingALookAndFeelGroupPutsBackThatGroupAlone() {
        using var directory = new StorageDirectory();
        var (app, _, _) = DeviceApp(directory);
        using var disposal = app;
        var changed = Appearance(app.Send(new AdoptDeviceAppearance(EveryAppearanceChoiceChanged())));

        var statusReset = Appearance(app.Send(new ResetLookAndFeelGroup(LookAndFeelGroup.TabStatus)));
        Assert.Equal(changed with { Tabs = changed.Tabs with { StatusStyle = TabStatusStyle.Badge, ShowsAudioVisualizer = true } },
            statusReset);
        var foldersReset = Appearance(app.Send(new ResetLookAndFeelGroup(LookAndFeelGroup.Folders)));
        Assert.Equal(statusReset with { Folders = DeviceAppearance.Default.Folders }, foldersReset);

        // Reset All leaves the choices other settings offer.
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
