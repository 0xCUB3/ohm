using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The extensions of the person's Spaces: the core checks every change and
/// install against its Space before an engine hears of it, never reveals a
/// locked Space's extensions, and lets one consent answer each copy of the
/// same package.
public sealed partial class BrowserContractsTests {
    /// A memory-only app over a two-Space saved session, whose default engine
    /// keeps extensions: WebKit on the Mac, beside a Chromium that keeps none,
    /// and Chromium on any other platform.
    private static (OhmApp App, Engine Lead, RecordingEngine Binding, Guid Workspace, Guid First, Guid Second,
        Guid FirstProfile, Guid SecondProfile) ExtensionHost(DevicePlatform? platform = null, string? copyName = null) {
        var session = TwoSpaceSession();
        if (copyName is not null) session["spaces"]![1]!["name"] = copyName;
        var app = platform is null ? new OhmApp() : new OhmApp(new AppConfiguration(null, platform));
        var binding = new RecordingEngine();
        var (lead, other) = platform is null ? (EngineKind.WebKit, EngineKind.Chromium) : (EngineKind.Chromium, EngineKind.WebKit);
        var engine = app.RegisterEngine(new EngineRegistration(lead,
            [.. EngineCapability.Required, EngineCapability.Extensions], IsDefault: true), binding.Run);
        app.RegisterEngine(new EngineRegistration(other, EngineCapability.Required, IsDefault: false), _ => { });
        var workspace = TestWorkspaces.Open(app, session);
        return (app, engine, binding, workspace, SpaceId(session["spaces"]![0]!), SpaceId(session["spaces"]![1]!),
            ProfileId(session["spaces"]![0]!), ProfileId(session["spaces"]![1]!));
    }

    private static InstalledExtension Installed(string id, bool changeable = true) =>
        new(id, Name: id, Version: "1.0", Description: "", Enabled: true, changeable, Permissions: ["Read your history"],
            FromWebStore: true, OptionsUrl: null, Pinned: false, ExtensionSiteAccess.Everywhere, UnavailableEngines: []);

    [Fact]
    public void AnExtensionChangeReachesItsEngineOnlyFromAnUnlockedSpaceOfThePersonsOwnWorkspace() {
        var (app, lead, binding, workspace, first, _, profile, _) = ExtensionHost();
        using var disposal = app;
        var privateWorkspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
        var privateSpace = app.Workspace(privateWorkspace).Current.Spaces[0].Id;

        app.Send(new ListExtensions(first));
        Assert.Equal(new ListEngineExtensions(profile), binding.Commands[^1]);
        app.Report(lead, new ExtensionsListed(profile, [Installed("managed", changeable: false), Installed("reader")]));
        var listed = Assert.IsType<InstalledExtensionsChanged>(Assert.Single(app.Drain()));
        Assert.Equal(profile, listed.ProfileId);

        app.Send(new ChangeExtension(first, "reader", ExtensionChange.Disable));
        Assert.Equal(new ChangeEngineExtension(profile, "reader", ExtensionChange.Disable), binding.Commands[^1]);
        var issued = binding.Commands.Count;
        Assert.Equal(new ExtensionNotChangeable("managed"),
            Refusal(app, new ChangeExtension(first, "managed", ExtensionChange.Remove)));
        Assert.Equal(new UnknownExtension("gone"), Refusal(app, new ChangeExtension(first, "gone", ExtensionChange.Pin)));
        // A private window runs no extension a person installed.
        Assert.Equal(new SpaceIsPrivate(privateSpace),
            Refusal(app, new InstallExtension(Guid.NewGuid(), privateSpace, "reader", [], PreApproved: false)));
        Assert.Equal(new SpaceIsPrivate(privateSpace), Refusal(app, new ListExtensions(privateSpace)));

        // A locked Space neither changes nor shows its extensions.
        app.Send(new SetSpaceAccess(workspace, first, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.Equal(new SpaceLocked(first), Refusal(app, new ChangeExtension(first, "reader", ExtensionChange.Enable)));
        Assert.Equal(new SpaceLocked(first), Refusal(app, new ListExtensions(first)));
        Assert.False(app.Query(new CanChangeExtensions(first)).Refusal is null);
        app.Report(lead, new ExtensionsListed(profile, [Installed("reader")]));
        Assert.DoesNotContain(app.Drain(), change => change is InstalledExtensionsChanged);
        Assert.Equal(issued, binding.Commands.Count);
    }

    [Fact]
    public void AnInstallAsksThePersonOnceAndTheirConsentAnswersEachCopyOfTheSamePackage() {
        var (app, lead, binding, _, first, second, firstProfile, secondProfile) = ExtensionHost();
        using var disposal = app;
        app.Report(lead, new ExtensionsListed(firstProfile, []));
        app.Report(lead, new ExtensionsListed(secondProfile, []));
        app.Drain();
        var install = Guid.NewGuid();
        var question = new ExtensionInstallQuestion("reader", "Reader", "2.1", "", ["Read your history", "Change data on sites"],
            Icon: null, CanWithholdSiteAccess: true, WithholdsSiteAccess: false);

        var destinations = app.Query(new ExtensionCopyDestinations(first, "reader"));
        Assert.Equal([second], destinations.SpaceIds);
        Assert.True(destinations.Listed);
        app.Send(new InstallExtension(install, first, "reader", [], PreApproved: false));
        Assert.Equal(new DownloadExtension(install, firstProfile, "reader"), binding.Commands[^1]);
        app.Report(lead, new ExtensionDownloaded(install));
        Assert.Equal(new InstallExtensionPackage(install, firstProfile), binding.Commands[^1]);

        // The person answers the first question, choosing a copy as they do.
        var asked = Guid.NewGuid();
        app.Report(lead, new ExtensionInstallRequested(asked, install, question));
        Assert.Contains(new ExtensionInstallAsked(asked, install, question), app.Drain());
        app.Send(new AnswerExtensionInstall(asked, Accepted: true, WithholdsSiteAccess: true, [second, first]));
        Assert.Equal(new SettleExtensionInstall(asked, Accepted: true, WithholdsSiteAccess: true), binding.Commands[^1]);
        app.Report(lead, new ExtensionInstalled(install, firstProfile));
        Assert.Equal(new InstallExtensionPackage(install, secondProfile), binding.Commands[^1]);

        // The copy's question for the same package and access is answered
        // with that consent, and nobody is asked again.
        var copy = Guid.NewGuid();
        app.Report(lead, new ExtensionInstallRequested(copy, install,
            question with { Permissions = ["Change data on sites", "Read your history"] }));
        Assert.Equal(new SettleExtensionInstall(copy, Accepted: true, WithholdsSiteAccess: true), binding.Commands[^1]);
        Assert.DoesNotContain(app.Drain(), change => change is ExtensionInstallAsked);
        app.Report(lead, new ExtensionInstalled(install, secondProfile));
        Assert.Equal(new EndExtensionInstall(install), binding.Commands[^1]);
        var installed = Assert.IsType<ExtensionInstallChanged>(app.Drain().Last()).Install;
        Assert.Equal((ExtensionInstallStage.Installed, 2), (installed.Stage, installed.InstalledCount));

        // A question for an install that ended is declined at once.
        var late = Guid.NewGuid();
        app.Report(lead, new ExtensionInstallRequested(late, install, question));
        Assert.Equal(new SettleExtensionInstall(late, Accepted: false, WithholdsSiteAccess: false), binding.Commands[^1]);
    }

    [Fact]
    public void ACopyIsSkippedWhenTheSpaceItInstallsInBeginsToBeDeleted() {
        var (app, lead, binding, workspace, first, second, firstProfile, secondProfile) = ExtensionHost();
        using var disposal = app;
        app.Report(lead, new ExtensionsListed(firstProfile, []));
        app.Report(lead, new ExtensionsListed(secondProfile, []));
        var install = Guid.NewGuid();
        app.Send(new InstallExtension(install, first, "reader", [second], PreApproved: true));
        app.Report(lead, new ExtensionDownloaded(install));
        app.Report(lead, new ExtensionInstalled(install, firstProfile));
        Assert.Equal(new InstallExtensionPackage(install, secondProfile), binding.Commands[^1]);
        app.Drain();

        var changes = app.Send(new BeginDeletingSpace(workspace, Guid.NewGuid(), second, Guid.NewGuid()));
        Assert.Equal(new EndExtensionInstall(install), binding.Commands[^1]);
        var ended = Assert.Single(changes.OfType<ExtensionInstallChanged>()).Install;
        Assert.Equal((ExtensionInstallStage.Installed, null, 1), (ended.Stage, ended.Failure, ended.InstalledCount));
    }

    /// A failed first install ends the install and says why, a copy that
    /// failed is skipped while the install still finishes, and closing the
    /// review stops an install under way.
    [Fact]
    public void AFailedFirstInstallEndsTheInstallAndAFailedCopyIsSkipped() {
        var (app, lead, binding, _, first, second, firstProfile, secondProfile) = ExtensionHost();
        using var disposal = app;
        app.Report(lead, new ExtensionsListed(firstProfile, []));
        app.Report(lead, new ExtensionsListed(secondProfile, []));

        var failing = Guid.NewGuid();
        app.Send(new InstallExtension(failing, first, "reader", [second], PreApproved: true));
        app.Report(lead, new ExtensionDownloaded(failing));
        app.Drain();
        app.Report(lead, new ExtensionInstallFailed(failing, firstProfile, ExtensionInstallFailure.Refused));
        Assert.Equal(new EndExtensionInstall(failing), binding.Commands[^1]);
        var failed = Assert.IsType<ExtensionInstallChanged>(app.Drain().Last()).Install;
        Assert.Equal((ExtensionInstallStage.Failed, ExtensionInstallFailure.Refused, 0),
            (failed.Stage, failed.Failure, failed.InstalledCount));

        var copying = Guid.NewGuid();
        app.Send(new InstallExtension(copying, first, "reader", [second], PreApproved: true));
        app.Report(lead, new ExtensionDownloaded(copying));
        app.Report(lead, new ExtensionInstalled(copying, firstProfile));
        Assert.Equal(new InstallExtensionPackage(copying, secondProfile), binding.Commands[^1]);
        app.Drain();
        app.Report(lead, new ExtensionInstallFailed(copying, secondProfile, ExtensionInstallFailure.Refused));
        Assert.Equal(new EndExtensionInstall(copying), binding.Commands[^1]);
        var copied = Assert.IsType<ExtensionInstallChanged>(app.Drain().Last()).Install;
        Assert.Equal((ExtensionInstallStage.Installed, null, 1), (copied.Stage, copied.Failure, copied.InstalledCount));

        var canceled = Guid.NewGuid();
        app.Send(new InstallExtension(canceled, first, "notes", [second], PreApproved: true));
        app.Drain();
        var stopped = Assert.Single(app.Send(new CancelExtensionInstall(canceled)).OfType<ExtensionInstallChanged>()).Install;
        Assert.Equal(new EndExtensionInstall(canceled), binding.Commands[^1]);
        Assert.Equal((ExtensionInstallStage.Failed, ExtensionInstallFailure.Canceled), (stopped.Stage, stopped.Failure));
        Assert.Empty(app.Send(new CancelExtensionInstall(canceled)));
    }
}
