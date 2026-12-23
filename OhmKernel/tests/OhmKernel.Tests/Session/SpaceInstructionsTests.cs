using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// What a person has every chat in a Space told: who may set it, that it stays
/// with its Space, and that no device erases it without having read it.
public sealed partial class BrowserContractsTests {
    #region Actions - Instructions

    /// The later writing wins whichever copy wins the record, clearing counts
    /// as writing, and a copy from a build that never knew instructions holds
    /// no opinion about them.
    [Fact]
    public void TheLaterInstructionsWinAndACopyWithoutThemErasesNothing() {
        var space = Fixed(3_400);
        var journal = new JournalUnderTest(Fixed(3_499));
        journal.Stage(SessionOf(SpaceOf(space, Fixed(3_490))), at: 300);
        var record = journal.Record(SyncRecordKind.Space, space)!;
        JsonObject Written(string? text, double at, ulong clock) => Edited(record, clock, Fixed(3_410 + (int)clock), value => {
            if (text is not null) value["instructions"] = text;
            value["instructionsModifiedAt"] = At(at);
        });
        var written = Written("Read TRACKER.md first.", at: 500, clock: 10);

        var older = ConvergedValue(SyncRecordKind.Space, space, written, Edited(record, 100, Fixed(3_411), value => value["name"] = "Renamed"));
        Assert.Equal(("Renamed", "Read TRACKER.md first."), (older["name"]!.GetValue<string>(), older["instructions"]!.GetValue<string>()));

        var stale = ConvergedValue(SyncRecordKind.Space, space, written, Written("Old words.", at: 400, clock: 90));
        Assert.Equal("Read TRACKER.md first.", stale["instructions"]!.GetValue<string>());

        var cleared = ConvergedValue(SyncRecordKind.Space, space, written, Written(null, at: 600, clock: 5));
        Assert.Null(cleared["instructions"]);
        Assert.Equal(600, Unix(cleared["instructionsModifiedAt"]), precision: 6);
    }

    /// A Space this device holds keeps its instructions when a record without
    /// them arrives, and takes them or their clearing from one with a time. A
    /// file from before instructions opens with none.
    [Fact]
    public void ASessionKeepsItsInstructionsUntilADeviceWritesOthers() {
        var space = Fixed(3_420);
        var local = SessionOf(SpaceOf(space, Fixed(3_491)));
        Assert.Equal(("", (DateTimeOffset?)null), Held(local));
        var journal = new JournalUnderTest(Fixed(3_498));
        journal.Stage(local, at: 300);
        local["spaces"]![0]!["instructions"] = "Be brief.";
        local["spaces"]![0]!["instructionsModifiedAt"] = At(400);

        Assert.Equal("Be brief.", Held(journal.Materialize(local)).Text);
        journal.Merge(Edited(journal.Record(SyncRecordKind.Space, space)!, 900, Fixed(3_421), value => {
            value["instructionsModifiedAt"] = At(500);
        }));
        Assert.Equal("", Held(journal.Materialize(local)).Text);

        static (string Text, DateTimeOffset? At) Held(JsonObject session) {
            var settings = StoredSessionCodec.DecodeSession(session).Spaces[0].Settings;
            return (settings.Instructions, settings.InstructionsModifiedAt);
        }
    }

    /// Only an unlocked Space's instructions change, within their limit, and a
    /// Sub-Space starts with none of its own.
    [Fact]
    public void InstructionsChangeOnlyInAnUnlockedSpaceAndStayWithIt() {
        var (open, locked, made) = (Fixed(3_430), Fixed(3_431), Fixed(3_432));
        using var device = new TestDevice(SessionOf(SpaceOf(open, Fixed(3_492), "Trip"), Locked(SpaceOf(locked, Fixed(3_493), "Work"))));
        IReadOnlyList<Change> Write(Guid space, string text) => device.Send(new SetSpaceInstructions(device.Workspace, space, text));
        Rejection Refused(Guid space, string text) => Assert.Throws<Rejected>(() => Write(space, text)).Rejection;
        SpaceSettings Settings(Guid space) => device.Authority.Current.Space(space)!.Settings;

        Write(open, "  Two lines.\r\nHere.  ");
        Assert.Equal("Two lines.\nHere.", Settings(open).Instructions);
        var writtenAt = Settings(open).InstructionsModifiedAt;
        Assert.NotNull(writtenAt);
        Assert.IsType<SpaceLocked>(Refused(locked, "Hello"));
        Assert.IsType<InstructionsTooLong>(Refused(open, new string('a', SpaceSettings.MaximumInstructions + 1)));

        device.Send(new AddSubSpace(device.Workspace, Guid.NewGuid(), made, open));
        Assert.Equal(("", (DateTimeOffset?)null), (Settings(made).Instructions, Settings(made).InstructionsModifiedAt));

        Write(open, " ");
        Assert.Equal("", Settings(open).Instructions);
        Assert.True(Settings(open).InstructionsModifiedAt > writtenAt);

        using var hidden = new TestDevice(OneSpaceSession(), WorkspaceKind.Private);
        Assert.IsType<PrivateSpaceHasNoInstructions>(Assert.Throws<Rejected>(() => hidden.Send(
            new SetSpaceInstructions(hidden.Workspace, hidden.Authority.Current.Spaces[0].Id, "Hello"))).Rejection);
    }

    #endregion
}
