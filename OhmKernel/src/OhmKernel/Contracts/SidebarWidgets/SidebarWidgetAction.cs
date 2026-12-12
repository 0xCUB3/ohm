namespace OhmKernel.Contracts;

/// What a card can offer, with the words and symbol the Mac card uses.
[HasVisitor]
public sealed class SidebarWidgetAction {
    #region Static Variables

    public static readonly SidebarWidgetAction ShowTab = new("showTab", "Show Tab", "globe");
    public static readonly SidebarWidgetAction HideNowPlaying = new("hideNowPlaying", "Hide Now Playing", "xmark",
        help: "Hide until this tab plays again");
    public static readonly SidebarWidgetAction Mute = new("mute", "Mute", "speaker.wave.2.fill");
    public static readonly SidebarWidgetAction Unmute = new("unmute", "Unmute", "speaker.slash.fill");
    public static readonly SidebarWidgetAction Play = new("play", "Play", "play.fill", isProminent: true);
    public static readonly SidebarWidgetAction Pause = new("pause", "Pause", "pause.fill", isProminent: true);
    public static readonly SidebarWidgetAction PreviousTrack = new("previousTrack", "Previous Track", "backward.fill");
    public static readonly SidebarWidgetAction NextTrack = new("nextTrack", "Next Track", "forward.fill");
    public static readonly SidebarWidgetAction HideUpdate = new("hideUpdate", "Hide Update", "xmark",
        help: "Hide until you check for updates");
    public static readonly SidebarWidgetAction OpenReleaseNotes = new("openReleaseNotes", "What's New", "",
        "Open the update's release notes");
    public static readonly SidebarWidgetAction SkipUpdate = new("skipUpdate", "Skip", "forward.end", "Skip This Version");
    public static readonly SidebarWidgetAction DownloadUpdate = new("downloadUpdate", "Download", "arrow.down.circle",
        "Download Update", isProminent: true);
    public static readonly SidebarWidgetAction DismissUpdate = new("dismissUpdate", "Dismiss", "xmark");

    public static IReadOnlyList<SidebarWidgetAction> All { get; } = [
        ShowTab, HideNowPlaying, Mute, Unmute, Play, Pause, PreviousTrack, NextTrack, HideUpdate, OpenReleaseNotes,
        SkipUpdate, DownloadUpdate, DismissUpdate
    ];

    #endregion

    #region Variables

    public string Name { get; }
    [Localized]
    public string Title { get; }
    public string Symbol { get; }
    [Localized]
    public string AccessibilityLabel { get; }
    [Localized]
    public string Help { get; }
    public bool IsProminent { get; }

    #endregion

    #region Constructors

    private SidebarWidgetAction(string name, string title, string symbol, string? accessibilityLabel = null,
        string? help = null, bool isProminent = false) {
        Name = name;
        Title = title;
        Symbol = symbol;
        AccessibilityLabel = accessibilityLabel ?? title;
        Help = help ?? AccessibilityLabel;
        IsProminent = isProminent;
    }

    #endregion

    #region Actions - Lookup

    public static SidebarWidgetAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion
}
