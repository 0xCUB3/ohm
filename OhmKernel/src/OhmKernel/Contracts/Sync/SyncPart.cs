using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A part of what sync carries that the person can keep off this device. One
/// that is off neither leaves nor arrives, and what each device has of it stays.
///
/// The device store spells a part as its `Name`, so a name never changes. A
/// part travels as its index in `All`, so `All` is append-only.
public sealed class SyncPart {
    #region Static Variables

    public static readonly SyncPart Spaces = new(name: "spaces", title: "Spaces and Tabs",
        [SyncRecordKind.Space, SyncRecordKind.Folder, SyncRecordKind.Tab]);
    public static readonly SyncPart History = new(name: "history", title: "History", [SyncRecordKind.History, SyncRecordKind.Archive]);
    public static readonly SyncPart AdBlocker = new(name: "ad-blocker", title: "Ad Blocker",
        [SyncRecordKind.AdBlockerSetting, SyncRecordKind.FilterText]);
    public static readonly SyncPart Settings = new(name: "settings", title: "Settings", [SyncRecordKind.Setting]);

    public static IReadOnlyList<SyncPart> All { get; } = [Spaces, History, AdBlocker, Settings];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the settings call it.
    [Localized]
    public string Title { get; }

    private readonly IReadOnlyList<SyncRecordKind> kinds;

    #endregion

    #region Constructors

    private SyncPart(string name, string title, IReadOnlyList<SyncRecordKind> kinds) {
        Name = name;
        Title = title;
        this.kinds = kinds;
    }

    #endregion

    #region Actions - Lookup

    public static SyncPart? Named(string? name) => All.FirstOrDefault(part => part.Name == name);

    /// The part records of `kind` are of.
    internal static SyncPart Of(SyncRecordKind kind) => All.First(part => part.kinds.Contains(kind));

    #endregion
}

/// Has this device sync `Part`, or keep it to itself. Nothing is deleted
/// anywhere either way.
public sealed record SetSyncPart(SyncPart Part, bool Syncs) : Intent {
    #region Actions - Sync

    internal override IReadOnlyList<Change> Route(OhmApp app) {
        app.Device.KeepSyncPart(Part, Syncs);
        return [];
    }

    #endregion
}

/// The parts this device keeps to itself.
public sealed record SyncPartsKeptHere : Query<SyncPartList> {
    #region Actions - Answering

    internal override SyncPartList Answer(OhmApp app) => new([.. app.Device.SyncPartsOff]);

    #endregion
}

public sealed record SyncPartList(IReadOnlyList<SyncPart> Parts);
