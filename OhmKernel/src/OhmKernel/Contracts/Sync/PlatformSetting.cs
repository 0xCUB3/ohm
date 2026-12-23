using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A setting the platform keeps itself that is about the person, so it syncs:
/// how Ohm looks, what the Start Page shows and how Ask's chats read. The
/// platform syncs these alone. What agents may do, which program answers, and
/// what notifies on a device are none of them, on purpose.
///
/// A setting travels as its index in `All`, so `All` is append-only, and is
/// named on the wire by its `Name`, so a name never changes.
public sealed class PlatformSetting {
    #region Static Variables

    public static readonly PlatformSetting Theme = new(name: "ohm.appearance.mode");
    public static readonly PlatformSetting CommandBarMode = new(name: "ohm.commandBar.defaultMode");
    public static readonly PlatformSetting StartPageFavorites = new(name: "ohm.emptyPage.showsFavorites");
    public static readonly PlatformSetting StartPageDeviceTabs = new(name: "ohm.emptyPage.showsDeviceTabs");
    public static readonly PlatformSetting StartPageClosedTabs = new(name: "ohm.emptyPage.showsRecentlyClosedTabs");
    public static readonly PlatformSetting StartPageChats = new(name: "ohm.emptyPage.showsRecentChats");
    public static readonly PlatformSetting AskAttachesPage = new(name: "ohm.ask.attachesPage");
    public static readonly PlatformSetting AskChatSwipes = new(name: "ohm.ask.chatSwipes");
    public static readonly PlatformSetting AskWorkingShelf = new(name: "ohm.ask.workingShelfEnabled");
    public static readonly PlatformSetting AskGroupsByFolder = new(name: "ohm.ask.groupsByFolder");
    public static readonly PlatformSetting AskWrapsCode = new(name: "ohm.ask.wrapsCode");
    public static readonly PlatformSetting AskFavoriteModels = new(name: "ohm.ask.favoriteModels");

    public static IReadOnlyList<PlatformSetting> All { get; } = [
        Theme, CommandBarMode, StartPageFavorites, StartPageDeviceTabs, StartPageClosedTabs, StartPageChats,
        AskAttachesPage, AskChatSwipes, AskWorkingShelf, AskGroupsByFolder, AskWrapsCode, AskFavoriteModels
    ];

    #endregion

    #region Variables

    /// The key the platform keeps it under in its defaults.
    public string Name { get; }

    #endregion

    #region Constructors

    private PlatformSetting(string name) => Name = name;

    #endregion

    #region Actions - Lookup

    public static PlatformSetting? Named(string? name) => All.FirstOrDefault(setting => setting.Name == name);

    #endregion
}

/// What the person set `Setting` to: a switch's or a choice's value, or
/// neither while it is as it starts.
public sealed record PlatformSettingValue(PlatformSetting Setting, bool? Flag, string? Text);

/// What the platform keeps of every `PlatformSetting` now, sent at launch and
/// whenever one changed.
public sealed record KeepPlatformSettings(IReadOnlyList<PlatformSettingValue> Values) : Intent {
    #region Actions - Sync

    internal override IReadOnlyList<Change> Route(OhmApp app) {
        app.Settings.Keep(Values);
        return [];
    }

    #endregion
}

/// Another device set these, which the platform keeps as if set here.
public sealed record PlatformSettingsArrived(IReadOnlyList<PlatformSettingValue> Values) : Change;
