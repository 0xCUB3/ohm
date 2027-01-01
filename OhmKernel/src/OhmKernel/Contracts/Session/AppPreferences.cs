using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// The app-wide behavior preferences of one installation: what a window opens with,
/// page translation and its per-language rules, spelling, automatic Picture in
/// Picture and whether it floats a video playing without sound, what closing a pinned tab and closing a saved tab each do, whether
/// an unloaded saved tab stays as it is or offers to be deleted, whether Split
/// View focus follows the pointer, whether local pages open with the developer
/// toolbar, whether holding a Most Recent Tab shortcut shows the recent tabs,
/// where among the open tabs a new tab opens and whether one opened from a tab
/// in a folder opens in that folder instead, whether quitting from the
/// keyboard or the Quit menu item asks first, how the command palette ranks
/// and arranges what it offers, whether the sidebar offers Tidy or shows
/// Now Playing, whether a window closes with its last open tab, and whether a
/// link another app opens gets a Quick Window of its own. Links in new tabs
/// can keep the source tab's engine when the site has no rule. Translation rules are in
/// ordinal order of their source language. The session keeps them out of its
/// own sync, and `BehaviorSettings` syncs them.
public sealed record AppPreferences(StartupBehavior Startup, bool OffersTranslation, bool AutomaticallyTranslates,
    IReadOnlyList<TranslationRule> TranslationRules, bool ChecksSpelling, bool AutomaticallyEntersPictureInPicture,
    SavedTabClosePolicy PinnedTabClose, SavedTabClosePolicy SavedTabClose, bool SavedTabFaviconReturnsToSavedUrl,
    bool UnloadedSavedTabsStay, bool SplitFocusFollowsMouse, bool AutomaticallyShowsDeveloperToolbar, bool ShowsRecentTabs,
    NewTabPosition NewTabPosition, bool NewTabsJoinFolder, bool ConfirmsQuit,
    PalettePreferences Palette, bool FloatsVideoOnAppSwitch, bool FloatsVideoOnDesktopSwitch,
    bool RedocksVideoOnFocus, bool OffersTabTidying = false, bool FloatsMutedVideo = false, bool HidesNowPlaying = false,
    bool ClosesWindowWithLastTab = true, bool OpensExternalLinksInMiniWindow = false, bool KeepsLinksInSameEngine = false) {
    #region Static Variables

    /// The documented defaults for a person who never chose, which a platform
    /// shows and applies until its session holds the record.
    public static AppPreferences Default { get; } = new(StartupBehavior.ShowStartPage, OffersTranslation: true,
        AutomaticallyTranslates: false, TranslationRules: [], ChecksSpelling: false, AutomaticallyEntersPictureInPicture: true,
        PinnedTabClose: SavedTabClosePolicy.ResumeLastLocation, SavedTabClose: SavedTabClosePolicy.ResumeLastLocation,
        SavedTabFaviconReturnsToSavedUrl: false, UnloadedSavedTabsStay: true,
        SplitFocusFollowsMouse: false,
        AutomaticallyShowsDeveloperToolbar: true, ShowsRecentTabs: true, NewTabPosition.Top, NewTabsJoinFolder: false,
        ConfirmsQuit: false, PalettePreferences.Default, FloatsVideoOnAppSwitch: false, FloatsVideoOnDesktopSwitch: false,
        RedocksVideoOnFocus: true, OffersTabTidying: false, FloatsMutedVideo: false);

    #endregion

    #region Variables

    /// Collections are owned when constructed or replaced on a copy.
    public IReadOnlyList<TranslationRule> TranslationRules {
        get;
        init => field = [.. value];
    } = [.. TranslationRules];

    #endregion

    #region Actions - Equality

    public bool Equals(AppPreferences? other) => other is not null
        && Startup == other.Startup
        && OffersTranslation == other.OffersTranslation
        && AutomaticallyTranslates == other.AutomaticallyTranslates
        && TranslationRules.SequenceEqual(other.TranslationRules)
        && ChecksSpelling == other.ChecksSpelling
        && AutomaticallyEntersPictureInPicture == other.AutomaticallyEntersPictureInPicture
        && PinnedTabClose == other.PinnedTabClose
        && SavedTabClose == other.SavedTabClose
        && SavedTabFaviconReturnsToSavedUrl == other.SavedTabFaviconReturnsToSavedUrl
        && UnloadedSavedTabsStay == other.UnloadedSavedTabsStay
        && SplitFocusFollowsMouse == other.SplitFocusFollowsMouse
        && AutomaticallyShowsDeveloperToolbar == other.AutomaticallyShowsDeveloperToolbar
        && ShowsRecentTabs == other.ShowsRecentTabs
        && NewTabPosition == other.NewTabPosition
        && NewTabsJoinFolder == other.NewTabsJoinFolder
        && ConfirmsQuit == other.ConfirmsQuit
        && Palette.Equals(other.Palette)
        && FloatsVideoOnAppSwitch == other.FloatsVideoOnAppSwitch
        && FloatsVideoOnDesktopSwitch == other.FloatsVideoOnDesktopSwitch
        && RedocksVideoOnFocus == other.RedocksVideoOnFocus
        && OffersTabTidying == other.OffersTabTidying
        && FloatsMutedVideo == other.FloatsMutedVideo
        && HidesNowPlaying == other.HidesNowPlaying
        && ClosesWindowWithLastTab == other.ClosesWindowWithLastTab
        && OpensExternalLinksInMiniWindow == other.OpensExternalLinksInMiniWindow
        && KeepsLinksInSameEngine == other.KeepsLinksInSameEngine;

    public override int GetHashCode() => HashCode.Combine(Startup, OffersTranslation, AutomaticallyTranslates,
        TranslationRules.Count, ChecksSpelling, AutomaticallyEntersPictureInPicture,
        HashCode.Combine(PinnedTabClose, SavedTabClose, OffersTabTidying, OpensExternalLinksInMiniWindow, KeepsLinksInSameEngine),
        HashCode.Combine(SavedTabFaviconReturnsToSavedUrl, UnloadedSavedTabsStay, SplitFocusFollowsMouse,
            AutomaticallyShowsDeveloperToolbar, ShowsRecentTabs, NewTabPosition, NewTabsJoinFolder,
            HashCode.Combine(ConfirmsQuit, Palette, FloatsVideoOnAppSwitch, FloatsVideoOnDesktopSwitch,
                RedocksVideoOnFocus, FloatsMutedVideo, HidesNowPlaying, ClosesWindowWithLastTab)));

    #endregion
}
