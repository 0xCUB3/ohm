using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// An engine's downloads in the core's ledger: each belongs to its page's
/// Space, the core judges its risk before its file has a place, where its file
/// goes and keeping a file the core or the engine warned about are prompts, the
/// person's row actions reach the engine, and a record's name never carries
/// characters that disguise the file.
public sealed partial class BrowserContractsTests {
    private static EngineDownload Transfer(Guid profile, Guid? page, EngineDownloadState state = EngineDownloadState.Preparing,
        long received = 0, long total = 100, EngineDownloadWarning? warning = null, string token = "",
        EngineDownloadInterruption? interruption = null, string? detail = null) =>
        new("7", profile, page, "report.pdf", Path: null, received, total, new DateTimeOffset(2026, 9, 25, 0, 0, 0, TimeSpan.Zero),
            Restored: false, Paused: false, state, warning, interruption, detail, token);

    /// The engine asking where `download`'s file goes, with the platform's
    /// facts about a file named `name` that it declares as `mime`.
    private static EngineDownloadDestinationRequested Destination(Guid prompt, EngineDownload download, string name,
        string? mime = null, bool userInitiated = true) =>
        new(prompt, download, name, ForcesPrompt: false,
            new DownloadRiskFacts(name, name, mime, ExtensionRunsCode: false, MimeTypeRunsCode: false, TypesRelated: null),
            userInitiated, SourceHost: "files.example");

    private static Guid ProfileOf(OhmApp app, Guid workspace, Guid space) =>
        app.Workspace(workspace).Current.Spaces.First(candidate => candidate.Id == space).ProfileId;

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void RecoveryCannotBypassWarningsOrSpaceAccess(bool locksSpace) {
        var (app, engine, binding, page, workspace, _, space, _) = LivePage();
        using var disposal = app;
        var profile = ProfileOf(app, workspace, space);
        var transfer = Transfer(profile, page, EngineDownloadState.Failed,
            warning: locksSpace ? null : EngineDownloadWarning.PolicyBlocked,
            interruption: EngineDownloadInterruption.Network) with { CanResume = true };
        app.Report(engine, new EngineDownloadChanged(transfer));
        var record = app.Drain().OfType<DownloadUpdated>().Last().Download;
        if (locksSpace) {
            app.Send(new SetSpaceAccess(workspace, space, SpaceAccessPolicy.DeviceOwnerAuthentication));
            app.Send(new LockSpace(space));
        } else {
            Assert.False(record.CanResume);
        }
        var commands = binding.Commands.Count;
        app.Send(new ResumeDownload(record.Id));
        Assert.Equal(commands, binding.Commands.Count);
    }

    [Fact]
    public void ADownloadNoSpaceCanHoldIsCancelledOnItsEngine() {
        var (app, engine, binding, _, _, _, _, _) = LivePage();
        using var disposal = app;
        var stranger = Guid.NewGuid();
        app.Report(engine, new EngineDownloadChanged(Transfer(stranger, page: null, EngineDownloadState.Downloading)));
        Assert.Empty(app.Drain());
        Assert.Equal(new CancelEngineDownload(stranger, "7"), binding.Commands[^1]);
    }

    [Fact]
    public void AWarnedDownloadAsksToBeKeptAndThePersonsRowActionsReachTheEngine() {
        var (app, engine, binding, page, workspace, _, space, _) = LivePage();
        using var disposal = app;
        var profile = ProfileOf(app, workspace, space);

        app.Report(engine, new EngineDownloadChanged(Transfer(profile, page, EngineDownloadState.AwaitingApproval,
            warning: EngineDownloadWarning.DangerousFile, token: "danger:file")));
        var asked = app.Drain();
        var record = asked.OfType<DownloadUpdated>().Last().Download;
        Assert.Equal(DownloadPhase.AwaitingApproval, record.Phase);
        var approval = Assert.IsType<DownloadApprovalAsked>(asked[^1]);
        Assert.Equal((record.Id, "report.pdf", DownloadWarning.DangerousFile),
            (approval.DownloadId, approval.Filename, approval.Warning));
        Assert.Contains(new PromptSettled(approval.PromptId), app.Send(new AnswerDownloadApproval(approval.PromptId, Approved: true)));
        Assert.Equal(new ApproveEngineDownload(profile, "7", "danger:file"), binding.Commands[^1]);

        // The person cancels it from its row, then clears it; a late report brings nothing back.
        app.Send(new CancelDownload(record.Id, "Canceled."));
        Assert.Equal(new CancelEngineDownload(profile, "7"), binding.Commands[^1]);
        app.Send(new RemoveDownload(record.Id));
        Assert.Equal(new RemoveEngineDownload(profile, "7"), binding.Commands[^1]);
        app.Report(engine, new EngineDownloadChanged(Transfer(profile, page, EngineDownloadState.Downloading, received: 80)));
        Assert.Empty(app.Drain());
    }

    [Fact]
    public void ADownloadTheCoreJudgesDangerousIsAskedAboutBeforeItsPlaceAndDecliningCancelsIt() {
        var (app, engine, binding, page, workspace, _, space, _) = LivePage();
        using var disposal = app;
        var profile = ProfileOf(app, workspace, space);
        var prompt = Guid.NewGuid();

        // An installer the site sent on its own asks first, with the core's
        // reason, its Space and only the host it came from.
        app.Report(engine, Destination(prompt, Transfer(profile, page) with { Filename = "installer.dmg" }, "installer.dmg",
            "application/x-apple-diskimage", userInitiated: false));
        var asked = app.Drain();
        var approval = Assert.IsType<DownloadApprovalAsked>(asked[^1]);
        Assert.Equal(DownloadRiskReason.ExecutableOrInstaller, Assert.Single(approval.Reasons));
        Assert.Equal((space, "installer.dmg", (DownloadWarning?)null, "files.example"),
            (approval.SpaceId, approval.Filename, approval.Warning, approval.SourceHost));
        Assert.DoesNotContain(asked, change => change is DownloadDestinationAsked);
        Assert.Equal(DownloadRiskReason.ExecutableOrInstaller,
            Assert.Single(asked.OfType<DownloadUpdated>().Last().Download.Risk!.Reasons));

        // Declining it cancels it on its engine without asking where it goes.
        var declined = app.Send(new AnswerDownloadApproval(approval.PromptId, Approved: false));
        Assert.Equal(new SettleDownloadDestination(prompt, Path: null), binding.Commands[^1]);
        Assert.DoesNotContain(declined, change => change is DownloadDestinationAsked);
        var canceled = declined.OfType<DownloadUpdated>().Last().Download;
        Assert.Equal((DownloadPhase.Canceled, "Canceled before downloading a potentially dangerous file."),
            (canceled.Phase, canceled.Message));
    }

    [Fact]
    public void AKeptDangerousDownloadIsAskedWhereItGoesAndItsEnginesWarningOfTheSameFactIsNotAskedAgain() {
        var (app, engine, binding, page, workspace, _, space, _) = LivePage();
        using var disposal = app;
        var profile = ProfileOf(app, workspace, space);
        var prompt = Guid.NewGuid();
        var installer = Transfer(profile, page) with { Filename = "installer.dmg" };
        app.Report(engine, Destination(prompt, installer, "installer.dmg", userInitiated: false));
        var approval = app.Drain().OfType<DownloadApprovalAsked>().Single();

        // Keeping it asks where it goes, and only then.
        var kept = app.Send(new AnswerDownloadApproval(approval.PromptId, Approved: true));
        Assert.Equal(new DownloadDestinationAsked(prompt, approval.DownloadId, space, "installer.dmg", ForcesPrompt: false), kept[^1]);
        // An engine reports the path in its own platform's form.
        app.Send(new AnswerDownloadDestination(prompt, Path.Combine(Path.GetTempPath(), "Downloads", "installer.dmg")));

        // The engine's warning that the file runs code is what the person
        // kept, so the core approves it without asking.
        app.Report(engine, new EngineDownloadChanged(installer with {
            State = EngineDownloadState.AwaitingApproval,
            Warning = EngineDownloadWarning.DangerousFile,
            ApprovalToken = "danger:file"
        }));
        Assert.DoesNotContain(app.Drain(), change => change is DownloadApprovalAsked);
        Assert.Equal(new ApproveEngineDownload(profile, "7", "danger:file"), binding.Commands[^1]);

        // A warning of something new asks, beside the core's reasons.
        app.Report(engine, new EngineDownloadChanged(installer with {
            State = EngineDownloadState.AwaitingApproval,
            Warning = EngineDownloadWarning.InsecureConnection,
            ApprovalToken = "insecure"
        }));
        var insecure = app.Drain().OfType<DownloadApprovalAsked>().Single();
        Assert.Equal((DownloadWarning.InsecureConnection, "files.example"),
            (insecure.Warning, insecure.SourceHost));
        Assert.Equal(DownloadRiskReason.ExecutableOrInstaller, Assert.Single(insecure.Reasons));
    }

    /// Choosing an action on a download's row, from its menu or its own
    /// button, names the Space, the download and the action, and the core does
    /// what the action does as the download stands:
    /// pausing, cancelling and clearing reach its engine, recovering a failed
    /// transfer asks the engine to resume it, and allowing a blocked automatic
    /// download starts it again. An action the row does not offer now changes
    /// nothing, nor does opening a finished file, which the platform does.
    [Fact]
    public void EachDownloadRowActionIsCarriedOutByTheCoreAsTheRowOffersIt() {
        var (app, engine, binding, page, workspace, window, space, _) = LivePage();
        using var disposal = app;
        var profile = ProfileOf(app, workspace, space);
        IReadOnlyList<Change> Choose(Guid downloadId, DownloadRowAction action) => app.Send(new ChooseMenuEntry(
            new DownloadMenuChoice(workspace, space, downloadId, action),
            new CommandContext(window, PageId: null, InterfaceLayoutDirection.LeftToRight)));

        string saved = Path.Combine(Path.GetTempPath(), "report.pdf");
        app.Report(engine, new EngineDownloadChanged(Transfer(profile, page, EngineDownloadState.Downloading, received: 40)
            with { Path = saved, CanPause = true }));
        var transfer = app.Drain().OfType<DownloadUpdated>().Last().Download;
        int issued = binding.Commands.Count;
        Assert.DoesNotContain(Choose(transfer.Id, DownloadRowAction.Remove), change => change is DownloadsRemoved);
        Assert.Empty(Choose(transfer.Id, DownloadRowAction.Resume).OfType<DownloadUpdated>());
        Assert.Equal(issued, binding.Commands.Count);

        Choose(transfer.Id, DownloadRowAction.Pause);
        Assert.Equal(new PauseEngineDownload(profile, "7"), binding.Commands[^1]);
        var canceled = Choose(transfer.Id, DownloadRowAction.Cancel).OfType<DownloadUpdated>().Single().Download;
        Assert.Equal((DownloadPhase.Canceled, "Canceled."), (canceled.Phase, canceled.Message));
        Assert.Equal(new CancelEngineDownload(profile, "7"), binding.Commands[^1]);
        Assert.Equal([transfer.Id], Choose(transfer.Id, DownloadRowAction.Remove).OfType<DownloadsRemoved>().Single().DownloadIds);
        Assert.Equal(new RemoveEngineDownload(profile, "7"), binding.Commands[^1]);

        app.Report(engine, new EngineDownloadChanged(Transfer(profile, page, EngineDownloadState.Failed,
            interruption: EngineDownloadInterruption.Network) with { DownloadId = "8", CanResume = true }));
        var failed = app.Drain().OfType<DownloadUpdated>().Last().Download;
        Choose(failed.Id, DownloadRowAction.Resume);
        Assert.Equal(new ResumeEngineDownload(profile, "8"), binding.Commands[^1]);

        var blocked = Guid.NewGuid();
        app.Send(new BeginDownload(blocked, profile, "automatic.pdf", DateTimeOffset.UnixEpoch, IsAcknowledged: false));
        app.Send(new BlockAutomaticDownload(blocked));
        Assert.Equal(DownloadPhase.Preparing,
            Choose(blocked, DownloadRowAction.Retry).OfType<DownloadUpdated>().Single().Download.Phase);

        var finished = Guid.NewGuid();
        app.Send(new BeginDownload(finished, profile, "done.pdf", DateTimeOffset.UnixEpoch, IsAcknowledged: false));
        app.Send(new SetDownloadDestination(finished, Path.Combine(Path.GetTempPath(), "done.pdf"), "done.pdf"));
        app.Send(new FinishDownload(finished, 1024));
        issued = binding.Commands.Count;
        Assert.Empty(Choose(finished, DownloadRowAction.Open).OfType<DownloadUpdated>());
        Assert.Equal(issued, binding.Commands.Count);
    }

    [Theory]
    [InlineData("folder/in‮exe.pdf", "inexe.pdf")]
    [InlineData("..\\secret​.txt..", "secret.txt")]
    [InlineData("a:b/c", "c")]
    [InlineData("  ", "download")]
    public void ADownloadsNameKeepsOnlyItsOwnSafeLastComponent(string suggested, string expected) {
        Assert.Equal(expected, DownloadFilename.Safe(suggested));
    }
}
