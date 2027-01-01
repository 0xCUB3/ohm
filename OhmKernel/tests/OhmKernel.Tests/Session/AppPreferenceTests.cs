using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// The persistent workspace imports the old settings once and keeps the
/// preferences on this device; the launch plan reads its startup choice.
public sealed partial class BrowserContractsTests {
    private static LaunchPlan LaunchPlan(Guid workspace, DevicePlatform? platform = null, LaunchEnvironment? environment = null) =>
        new(workspace, platform ?? DevicePlatform.Desktop, environment ?? LaunchEnvironment.Installed);

    [Fact]
    public void AStoredCloseChoiceFromBeforePinnedAndSavedTabsChoseApartSeedsBoth() {
        var session = SavedSession().Document["session"]!;
        session["appPreferences"] = new JsonObject { ["savedTabClosePolicy"] = "returnToSavedURL" };
        byte[] saved;
        using (var device = new TestDevice(session)) {
            var preferences = device.Authority.Current.AppPreferences!;
            Assert.Equal((SavedTabClosePolicy.ReturnToSavedUrl, SavedTabClosePolicy.ReturnToSavedUrl),
                (preferences.PinnedTabClose, preferences.SavedTabClose));
            device.Send(new SetAppPreferences(device.Workspace,
                preferences with { PinnedTabClose = SavedTabClosePolicy.ResumeLastLocation }));
            saved = device.Authority.Checkpoint().Read("core");
        }

        // The record is written back with a choice for each and without the
        // shared one, so changing one choice never brings the other back.
        var stored = JsonNode.Parse(saved)!["appPreferences"]!.AsObject();
        Assert.Equal(("resumeLastLocation", "returnToSavedURL", false), (stored["pinnedTabsAfterClosing"]!.GetValue<string>(),
            stored["savedTabsAfterClosing"]!.GetValue<string>(), stored.ContainsKey("savedTabClosePolicy")));
        using var relaunched = new TestDevice(JsonNode.Parse(saved)!);
        var restored = relaunched.Authority.Current.AppPreferences!;
        Assert.Equal((SavedTabClosePolicy.ResumeLastLocation, SavedTabClosePolicy.ReturnToSavedUrl),
            (restored.PinnedTabClose, restored.SavedTabClose));
    }

    [Fact]
    public void PictureInPictureSwitchPreferencesPersistIndependentlyOfTheTabSwitch() {
        var session = SavedSession().Document["session"]!;
        session["appPreferences"] = new JsonObject { ["automaticallyEntersPictureInPicture"] = false };
        byte[] saved;
        using (var device = new TestDevice(session)) {
            var preferences = device.Authority.Current.AppPreferences!;
            Assert.False(preferences.AutomaticallyEntersPictureInPicture);
            Assert.False(preferences.FloatsVideoOnAppSwitch);
            Assert.False(preferences.FloatsVideoOnDesktopSwitch);
            Assert.True(preferences.RedocksVideoOnFocus);
            Assert.False(preferences.FloatsMutedVideo);

            var appSwitch = preferences with { FloatsVideoOnAppSwitch = true };
            device.Send(new SetAppPreferences(device.Workspace, appSwitch));
            Assert.Equal(appSwitch, device.Authority.Current.AppPreferences);

            var desktopSwitch = appSwitch with { FloatsVideoOnDesktopSwitch = true, RedocksVideoOnFocus = false };
            desktopSwitch = desktopSwitch with { FloatsMutedVideo = true };
            device.Send(new SetAppPreferences(device.Workspace, desktopSwitch));
            Assert.Equal(desktopSwitch, device.Authority.Current.AppPreferences);
            saved = device.Authority.Checkpoint().Read("core");
        }

        using var relaunched = new TestDevice(JsonNode.Parse(saved)!);
        var restored = relaunched.Authority.Current.AppPreferences!;
        Assert.False(restored.AutomaticallyEntersPictureInPicture);
        Assert.True(restored.FloatsVideoOnAppSwitch);
        Assert.True(restored.FloatsVideoOnDesktopSwitch);
        Assert.False(restored.RedocksVideoOnFocus);
        Assert.True(restored.FloatsMutedVideo);
    }

    /// Older sessions open external links in tabs and use the default engine for unruled links.
    [Fact]
    public void LinkOpeningPreferencesAreOptInAndSurviveRelaunch() {
        var session = SavedSession().Document["session"]!;
        session["appPreferences"] = new JsonObject { ["startupBehavior"] = "lastActiveTab" };
        byte[] saved;
        using (var device = new TestDevice(session)) {
            Assert.False(device.Authority.Current.AppPreferences!.OpensExternalLinksInMiniWindow);
            Assert.False(device.Authority.Current.AppPreferences.KeepsLinksInSameEngine);
            device.Send(new SetAppPreferenceSwitch(device.Workspace, AppPreferenceSwitch.OpensExternalLinksInMiniWindow, true));
            device.Send(new SetAppPreferenceSwitch(device.Workspace, AppPreferenceSwitch.KeepsLinksInSameEngine, true));
            saved = device.Authority.Checkpoint().Read("core");
        }
        using var relaunched = new TestDevice(JsonNode.Parse(saved)!);
        Assert.True(relaunched.Authority.Current.AppPreferences!.OpensExternalLinksInMiniWindow);
        Assert.True(relaunched.Authority.Current.AppPreferences.KeepsLinksInSameEngine);
    }

    [Fact]
    public void CloudReplacementNeverCarriesOrReplacesAppPreferences() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session["appPreferences"] = new JsonObject { ["startupBehavior"] = "lastActiveTab", ["futureChoice"] = 3 };
        var journal = new NativeSyncJournal(Bytes(JournalDocument(SyncTabRecord(fixture.Tab, fixture.Space, 1, Guid.NewGuid()))));
        var transition = Transition(journal, session.DeepClone(), new JsonArray(), replacing: true, now: 800000000.0);
        Assert.True(JsonNode.DeepEquals(session["appPreferences"], transition.Materialization["session"]!["appPreferences"]));
    }
}
