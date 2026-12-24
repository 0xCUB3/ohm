using System.Text.Json.Nodes;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// What an earlier version had every chat in a Space told. Nothing uses it now,
/// and nothing loses it: files keep it and devices go on syncing it.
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

    /// A Space this device holds keeps its instructions through its own edits and
    /// when a record without them arrives, and takes them or their clearing from
    /// one with a time, as an older device writes it.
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

        var edited = StoredSessionCodec.DecodeSession(local);
        var renamed = edited with { Spaces = [edited.Spaces[0].Configured(edited.Spaces[0].Settings with { Name = "Renamed" })] };
        Assert.Equal("Be brief.", Held(StoredSessionCodec.Encode(renamed)).Text);

        static (string Text, DateTimeOffset? At) Held(JsonObject session) {
            var written = StoredSessionCodec.DecodeSession(session).Spaces[0].Instructions;
            return (written?.Text ?? "", written?.ModifiedAt);
        }
    }

    #endregion
}
