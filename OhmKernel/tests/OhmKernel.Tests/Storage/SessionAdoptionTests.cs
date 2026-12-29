using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Recovery checkpoints: a file that cannot be opened is restored from the
/// recovery checkpoint the last good launch kept.
public sealed partial class BrowserContractsTests {
    /// The session core (with each Space's history inside it) and sync
    /// journal from the stored-session fixture.
    private static (JsonObject Core, JsonObject Journal) InstalledSessionParts() {
        var parts = StoredParts(Path.Combine(AppContext.BaseDirectory, "Storage", "Fixtures", "installed-session.sqlite"));
        var core = StoredCore(parts);
        foreach (var space in core["spaces"]!.AsArray()) {
            space!["history"] = JsonNode.Parse(parts[$"history.{SpaceId(space).ToString().ToUpperInvariant()}"]);
        }
        var journal = JsonNode.Parse(parts["journal"])!.AsObject();
        return (core, journal);
    }

    /// The session `app` keeps in its file, opened as a launch opens it.
    private static NativeSessionAuthority StoredSession(OhmApp app) => app.Workspace(TestWorkspaces.OpenStored(app).Workspace);

    /// The session `app` keeps in its file, opened as a launch opens it, in
    /// the stored format with each Space's history inside it.
    private static JsonObject StoredDocument(OhmApp app) => StoredSessionCodec.Encode(StoredSession(app).Current);

    private static void AssertSameSession(JsonObject expected, JsonNode actual) {
        var differences = StoredJson.Differences(expected, actual, StoredJson.Comparison.AsSwiftReads);
        Assert.True(differences.Count == 0, string.Join(Environment.NewLine, differences));
    }

    [Fact]
    public void ARestoreReplacesAFileTheCoreCannotOpenWithTheCheckpointAndPreservesIt() {
        using var directory = new StorageDirectory();
        var (core, journal) = InstalledSessionParts();
        WriteStoredFile(directory.File, core, journal);
        var configuration = new AppConfiguration(directory.Path, DevicePlatform.Desktop);
        JsonNode expected;
        using (var app = new OhmApp(configuration)) {
            expected = StoredDocument(app);
        }
        var broken = "not a session"u8.ToArray();
        var sidecar = "preserve this WAL"u8.ToArray();
        File.WriteAllBytes(directory.File, broken);
        File.WriteAllBytes(directory.File + "-wal", sidecar);
        Assert.IsType<StorageUnreadable>(Assert.Throws<Rejected>(() => new OhmApp(configuration)).Rejection);

        Assert.Equal((CoreStatus.Ok, (Rejection?)null), AppClient.Restore(configuration));

        using (var restored = new OhmApp(configuration)) {
            AssertSameSession(expected.AsObject(), StoredDocument(restored));
            var carried = JsonNode.Parse(restored.StoredSync!.Snapshot.Read())!;
            // A new device identity, so no version issued after the checkpoint is reissued.
            Assert.NotEqual(journal["deviceID"]!.GetValue<string>(), carried["deviceID"]!.GetValue<string>());
            foreach (var member in new[] { "logicalClock", "records", "pendingRecordIDs" })
                Assert.True(StoredJson.Differences(journal[member], carried[member], StoredJson.Comparison.AsSwiftReads).Count == 0, member);
        }
        var preserved = Assert.Single(Directory.GetDirectories(directory.Path, "Recovery-*"));
        Assert.Equal(broken, File.ReadAllBytes(Path.Combine(preserved, SessionStorage.FileName)));
        Assert.Equal(sidecar, File.ReadAllBytes(Path.Combine(preserved, SessionStorage.FileName + "-wal")));
        Assert.True(File.Exists(directory.File + ".cloud-recovery"));
        Assert.False(File.Exists(directory.File + ".restore-pending"));
    }

    [Fact]
    public void AnUnusableCheckpointLeavesTheFileAloneAndAnInterruptedRestoreCanResume() {
        using var directory = new StorageDirectory();
        var (core, journal) = InstalledSessionParts();
        var configuration = new AppConfiguration(directory.Path, DevicePlatform.Desktop);
        Assert.Equal((CoreStatus.Rejected, (Rejection?)new RecoveryCheckpointUnusable(StorageFailure.Unavailable)), AppClient.Restore(configuration));
        WriteStoredFile(directory.File, core, journal);
        using (var app = new OhmApp(configuration)) { }
        var checkpoint = File.ReadAllBytes(directory.Recovery);

        var original = "original bytes"u8.ToArray();
        File.WriteAllBytes(directory.File, original);
        File.WriteAllBytes(directory.Recovery, "invalid checkpoint"u8.ToArray());
        Assert.Equal((CoreStatus.Rejected, (Rejection?)new RecoveryCheckpointUnusable(StorageFailure.Damaged)), AppClient.Restore(configuration));
        Assert.Equal(original, File.ReadAllBytes(directory.File));
        Assert.False(File.Exists(directory.File + ".restore-pending"));

        // A restore that stopped after setting the file aside refuses the
        // directory, so a fresh seed can never stand in, and runs again.
        File.WriteAllBytes(directory.Recovery, checkpoint);
        File.Delete(directory.File);
        File.WriteAllBytes(directory.File + ".restore-pending", []);
        Assert.IsType<StorageRestoreInterrupted>(Assert.Throws<Rejected>(() => new OhmApp(configuration)).Rejection);
        Assert.Equal((CoreStatus.Ok, (Rejection?)null), AppClient.Restore(configuration));
        using var restored = new OhmApp(configuration);
        Assert.NotNull(restored.StoredSync);
    }
}
