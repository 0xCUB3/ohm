using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The cloud transport's state on this device: what the device store keeps of
/// it and the rules for a full pull, an account change, and this device's
/// overwrite.
public sealed partial class BrowserContractsTests {
    private const int TransportSchema = 3;

    private static CloudTransportState Transport(OhmApp app, CloudTransportIntent intent) =>
        Assert.Single(app.Send(intent).OfType<CloudTransportChanged>()).State;

    private static CloudRecordFields[] KeptFields(OhmApp app, params string[] names) =>
        [.. app.Query(new CloudFieldsOf(names)).Records];

    [Fact]
    public void AnOlderSchemaLeavesTheCursorAndServerFieldsBehindButKeepsTheDecisions() {
        using var directory = new StorageDirectory();
        using (var app = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            var opened = Transport(app, new OpenCloudTransport(TransportSchema));
            Assert.True(opened.IsAdopted);
            Assert.Equal((false, false, false, (byte[]?)null), (opened.RequiresFullPull, opened.AwaitsAccountDecision,
                opened.OverwritesCloud, opened.EngineState));

            app.CloudTransport.Reset(overwritesCloud: true);
            long merge = Assert.Single(app.Send(new BeginCloudMerge()).OfType<CloudMergeBegan>()).MergeId;
            Transport(app, new FinishCloudMerge(merge, Succeeded: false, FullSnapshot: false));
            Transport(app, new ObserveCloudAccountChange(CloudAccountTransition.SwitchAccounts));
            Transport(app, new SaveCloudEngineState([7]));
            Transport(app, new RecordCloudFields([new("space:A", [8], null)], []));
        }
        using var upgraded = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        var reopened = Transport(upgraded, new OpenCloudTransport(TransportSchema + 1));
        Assert.Equal((true, true, true, (byte[]?)null), (reopened.RequiresFullPull, reopened.AwaitsAccountDecision, reopened.OverwritesCloud,
            reopened.EngineState));
        Assert.Empty(KeptFields(upgraded, "space:A"));
    }

    [Fact]
    public void OnlyAnAccountChangeThatAlwaysPausesWaitsForTheFirstDecision() {
        foreach (var transition in CloudAccountTransition.All) {
            using var app = new OhmApp();
            Transport(app, new OpenCloudTransport(TransportSchema));
            Assert.Equal(transition.AlwaysPauses, Transport(app, new ObserveCloudAccountChange(transition)).AwaitsAccountDecision);
            // A sign-in never ends a pause another change began.
            Transport(app, new ObserveCloudAccountChange(CloudAccountTransition.SwitchAccounts));
            Assert.True(Transport(app, new ObserveCloudAccountChange(CloudAccountTransition.SignIn)).AwaitsAccountDecision);
        }
    }

    [Fact]
    public void RemovingOhmsICloudDataForgetsTheCursorUnlessThisDeviceRestoresTheZone() {
        foreach (var loss in CloudZoneLoss.All) {
            using var app = new OhmApp();
            Transport(app, new OpenCloudTransport(TransportSchema));
            Transport(app, new SaveCloudEngineState([1, 2, 3]));
            Transport(app, new RecordCloudFields([new("space:A", [1, 2, 3], 2), new("tab:B", [4, 5, 6], null)], []));
            var forgotten = Transport(app, new ForgetCloudZone(loss));
            Assert.Equal(loss.RestoresLocalRecords, forgotten.EngineState is not null);
            Assert.Empty(KeptFields(app, "space:A", "tab:B"));
        }
    }

    [Fact]
    public void AFailedMergeKeepsTheFullPullUntilAFullSnapshotIsTakenWithNoneFailingMeanwhile() {
        using var directory = new StorageDirectory();
        long Begin(OhmApp app) => Assert.Single(app.Send(new BeginCloudMerge()).OfType<CloudMergeBegan>()).MergeId;
        using (var app = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            Transport(app, new OpenCloudTransport(TransportSchema));
            long ok = Begin(app);
            Assert.True(app.Query(new CloudTransport()).RequiresFullPull);
            Assert.False(Transport(app, new FinishCloudMerge(ok, Succeeded: true, FullSnapshot: false)).RequiresFullPull);
            Assert.True(Transport(app, new FinishCloudMerge(Begin(app), Succeeded: false, FullSnapshot: false)).RequiresFullPull);
        }
        // The failure survives a launch; only a full snapshot recovers it.
        using var relaunched = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        Assert.True(relaunched.Query(new CloudTransport()).RequiresFullPull);
        Assert.True(Transport(relaunched, new FinishCloudMerge(Begin(relaunched), Succeeded: true, FullSnapshot: false)).RequiresFullPull);
        long snapshot = Begin(relaunched), overlapping = Begin(relaunched);
        Assert.True(Transport(relaunched, new FinishCloudMerge(snapshot, Succeeded: true, FullSnapshot: true)).RequiresFullPull);
        Assert.False(Transport(relaunched, new FinishCloudMerge(overlapping, Succeeded: true, FullSnapshot: false)).RequiresFullPull);
        // A snapshot a failure overtook recovers nothing.
        long overtaken = Begin(relaunched);
        Transport(relaunched, new FinishCloudMerge(Begin(relaunched), Succeeded: false, FullSnapshot: false));
        Assert.True(Transport(relaunched, new FinishCloudMerge(overtaken, Succeeded: true, FullSnapshot: true)).RequiresFullPull);
        Assert.Equal(new UnknownCloudMerge(overtaken), Assert.Throws<Rejected>(() =>
            relaunched.Send(new FinishCloudMerge(overtaken, Succeeded: true, FullSnapshot: true))).Rejection);
    }

    [Fact]
    public void ThisDevicesOverwriteLastsUntilEverythingItStagedHasUploaded() {
        using var directory = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        document.Remove("disposableSeedMarker");
        using (var app = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            var answered = app.Send(Initialization(document));
            var (_, opened) = TestWorkspaces.OpenStored(app);
            _ = DrainLaunch(app, [.. answered, .. opened]);
            Transport(app, new OpenCloudTransport(TransportSchema));
            app.CloudTransport.Reset(overwritesCloud: true);
            Assert.True(Transport(app, new SettleCloudOverwrite()).OverwritesCloud);
        }
        using var relaunched = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        _ = TestWorkspaces.OpenStored(relaunched);
        Assert.True(Transport(relaunched, new SettleCloudOverwrite()).OverwritesCloud);
        var pending = relaunched.Query(new PendingUploads()).Records;
        var batch = relaunched.Query(new RecordsToUpload(pending));
        relaunched.Send(new AcknowledgeUploads([.. batch.Records.Select(upload => new UploadedRecord(new(upload.Kind, upload.Id),
            upload.Version))], []));
        Assert.False(Transport(relaunched, new SettleCloudOverwrite()).OverwritesCloud);
    }

    [Fact]
    public void ARestoredSessionPullsEverythingAgainAndKeepsAnAccountDecisionThatWaits() {
        using var directory = new StorageDirectory();
        string marker = directory.File + ".cloud-recovery";
        // Before the adoption, the marker is honoured as the state is adopted.
        File.WriteAllBytes(marker, []);
        using (var app = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            var adopted = Transport(app, new OpenCloudTransport(TransportSchema));
            Assert.Equal((true, false, false, (byte[]?)null), (adopted.RequiresFullPull, adopted.AwaitsAccountDecision,
                adopted.OverwritesCloud, adopted.EngineState));
            Assert.Empty(KeptFields(app, "space:A"));
            Assert.False(File.Exists(marker));
            app.CloudTransport.Reset(overwritesCloud: true);
            Transport(app, new ObserveCloudAccountChange(CloudAccountTransition.SignOut));
            Transport(app, new SaveCloudEngineState([9]));
            Transport(app, new RecordCloudFields([new("space:A", [1], 3)], []));
        }
        // After it, the next launch starts over.
        File.WriteAllBytes(marker, []);
        using var relaunched = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        var recovered = relaunched.Query(new CloudTransport());
        Assert.Equal((true, true, false, (byte[]?)null), (recovered.RequiresFullPull, recovered.AwaitsAccountDecision,
            recovered.OverwritesCloud, recovered.EngineState));
        Assert.Empty(KeptFields(relaunched, "space:A"));
        Assert.False(File.Exists(marker));
    }

    [Fact]
    public void AStartOverWhoseSaveFailsKeepsNeedsRecoveryUntilASaveSucceeds() {
        using var directory = new StorageDirectory();
        using var app = new OhmApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        long Begin() => Assert.Single(app.Send(new BeginCloudMerge()).OfType<CloudMergeBegan>()).MergeId;
        Transport(app, new OpenCloudTransport(TransportSchema));
        Assert.True(Transport(app, new FinishCloudMerge(Begin(), Succeeded: false, FullSnapshot: false)).RequiresFullPull);

        using (var connection = OhmKernel.Application.SqliteConnection.Open(directory.File, OhmKernel.Application.Sqlite.OpenReadWrite))
            connection.Execute("CREATE TRIGGER refuse_cloud_transport BEFORE INSERT ON device_cloud_transport "
                + "BEGIN SELECT RAISE(ABORT, 'refused'); END");
        var refused = Assert.Throws<Rejected>(() => app.CloudTransport.Reset(overwritesCloud: false));
        Assert.IsType<SaveFailed>(refused.Rejection);

        using (var connection = OhmKernel.Application.SqliteConnection.Open(directory.File, OhmKernel.Application.Sqlite.OpenReadWrite))
            connection.Execute("DROP TRIGGER refuse_cloud_transport");
        // Because NeedsRecovery stayed true, a non-full-snapshot merge cannot clear RequiresFullPull.
        Assert.True(Transport(app, new FinishCloudMerge(Begin(), Succeeded: true, FullSnapshot: false)).RequiresFullPull);

        // Once StartOver saves successfully, NeedsRecovery clears and a normal merge finishes clean.
        app.CloudTransport.Reset(overwritesCloud: false);
        Assert.False(app.Query(new CloudTransport()).RequiresFullPull);
        Assert.False(Transport(app, new FinishCloudMerge(Begin(), Succeeded: true, FullSnapshot: false)).RequiresFullPull);
    }
}
