namespace OhmKernel.Contracts;

/// The words a Settings page shows beside what its own fixed sets name, such
/// as a slider's readout. Each member's `Text` is the Mac's String Catalog key
/// for the same words, `%lld` standing for a count, so both platforms read one
/// translation. A label travels as its index in `All`, so `All` is
/// append-only.
public sealed class SettingsLabel {
    #region Static Variables

    /// A length of time that is none at all, as `OhmSettingSliderReadout.milliseconds(zero:)` names it.
    public static readonly SettingsLabel Instant = new(name: "instant", text: "Instant");

    /// A length of time in milliseconds, as `OhmSettingSliderReadout.milliseconds(zero:)` writes it.
    public static readonly SettingsLabel Milliseconds = new(name: "milliseconds", text: "%lld ms");

    /// The question asked before the palette forgets what it learned, as `BrowserPaletteTypingSettingsSection` asks it.
    public static readonly SettingsLabel ClearLearnedChoicesQuestion = new(name: "clearLearnedChoicesQuestion",
        text: "Clear what the palette learned?");

    /// What forgetting the palette's learned choices does, under that question.
    public static readonly SettingsLabel ClearLearnedChoicesMessage = new(name: "clearLearnedChoicesMessage",
        text: "The palette forgets which results you chose for what you typed.");

    /// The button that confirms forgetting them.
    public static readonly SettingsLabel ClearLearnedChoices = new(name: "clearLearnedChoices", text: "Clear Learned Choices");

    // Ad Blocking

    /// Shown beside Blocking when a filter list was turned against the chosen level.
    public static readonly SettingsLabel Customized = new(name: "customized", text: "Customized");

    /// Shown under a filter list whose last update attempt failed.
    public static readonly SettingsLabel FilterListUpdateFailed = new(name: "filterListUpdateFailed", text: "Couldn’t update");

    /// Shown beside Updated while filter list updates are running.
    public static readonly SettingsLabel FilterListUpdating = new(name: "filterListUpdating", text: "Updating…");

    /// Shown beside Updated before any active filter list has downloaded.
    public static readonly SettingsLabel FilterListNotYetUpdated = new(name: "filterListNotYetUpdated", text: "Not yet");

    /// Button that checks filter list updates immediately.
    public static readonly SettingsLabel FilterListUpdateNow = new(name: "filterListUpdateNow", text: "Update Now");

    /// Accessibility label for the custom filter list address input.
    public static readonly SettingsLabel FilterListAddress = new(name: "filterListAddress", text: "Filter list address");

    /// Button that subscribes to the entered custom filter list address.
    public static readonly SettingsLabel AddFilterList = new(name: "addFilterList", text: "Add List");

    /// Shown under a custom filter list that exceeded the core's size or rule limit.
    public static readonly SettingsLabel FilterListTooLarge = new(name: "filterListTooLarge", text: "Too large to use");

    /// Accessibility label and tooltip for removing a custom filter list.
    public static readonly SettingsLabel RemoveFilterList = new(name: "removeFilterList", text: "Remove %@");

    /// Shown when the person tries to add more custom filter lists than the core keeps.
    public static readonly SettingsLabel CustomFilterListLimitReached = new(name: "customFilterListLimitReached",
        text: "You can add up to %lld lists.");

    /// Shown when the entered custom filter list address is not a valid https URL.
    public static readonly SettingsLabel EnterHttpsAddress = new(name: "enterHttpsAddress", text: "Enter an https address.");

    /// Button that discards unsaved edits in My Filters.
    public static readonly SettingsLabel Revert = new(name: "revert", text: "Revert");

    /// Button that saves edits in My Filters.
    public static readonly SettingsLabel Save = new(name: "save", text: "Save");

    /// Shown when My Filters exceeds the core's maximum size.
    public static readonly SettingsLabel CustomFiltersTooLarge = new(name: "customFiltersTooLarge",
        text: "These filters are too long to keep.");

    /// Search field placeholder and label for long blocking-off site lists.
    public static readonly SettingsLabel SearchSites = new(name: "searchSites", text: "Search Sites");

    /// Shown when no sites have blocking turned off.
    public static readonly SettingsLabel NoBlockingSites = new(name: "noBlockingSites", text: "None");

    /// Shown when a site search matches none of the sites with blocking off.
    public static readonly SettingsLabel NoSitesFound = new(name: "noSitesFound", text: "No Sites Found");

    /// Accessibility label and tooltip for turning blocking back on for a site.
    public static readonly SettingsLabel TurnOnBlockingForSite = new(name: "turnOnBlockingForSite",
        text: "Turn on blocking for %@");

    // Shortcuts

    /// Placeholder and accessibility label for the shortcut search field.
    public static readonly SettingsLabel SearchShortcuts = new(name: "searchShortcuts", text: "Search shortcuts");

    /// Button that asks to restore every Ohm shortcut to its default.
    public static readonly SettingsLabel ResetAllEllipsis = new(name: "resetAllEllipsis", text: "Reset All…");

    /// Badge shown beside a customized shortcut recorder.
    public static readonly SettingsLabel CustomShortcut = new(name: "customShortcut", text: "Custom");

    /// Tooltip for a shortcut row's actions menu button.
    public static readonly SettingsLabel ShortcutActions = new(name: "shortcutActions", text: "Shortcut Actions");

    /// Accessibility label for a shortcut row's actions menu button.
    public static readonly SettingsLabel ShortcutActionsForCommand = new(name: "shortcutActionsForCommand",
        text: "Actions for %@");

    /// Confirmation title when recorded keys already belong to another command.
    public static readonly SettingsLabel ShortcutAlreadyInUse = new(name: "shortcutAlreadyInUse",
        text: "Shortcut Already in Use");

    /// Confirmation button when replacing another command's shortcut.
    public static readonly SettingsLabel ReplaceExistingShortcut = new(name: "replaceExistingShortcut",
        text: "Replace Existing Shortcut");

    /// Confirmation title when resetting all Ohm shortcuts.
    public static readonly SettingsLabel ResetAllShortcutsQuestion = new(name: "resetAllShortcutsQuestion",
        text: "Reset all Ohm shortcuts?");

    /// Confirmation message when resetting all Ohm shortcuts.
    public static readonly SettingsLabel ResetAllShortcutsMessage = new(name: "resetAllShortcutsMessage",
        text: "Every Ohm command will return to its default shortcut.");

    /// Destructive confirmation button for resetting all Ohm shortcuts.
    public static readonly SettingsLabel ResetOhmShortcuts = new(name: "resetOhmShortcuts",
        text: "Reset Ohm Shortcuts");

    /// Footnote under the shortcut groups.
    public static readonly SettingsLabel ShortcutGuidance = new(name: "shortcutGuidance",
        text: "Click a shortcut, then press the new keys.");

    /// Validation message for an unusable shortcut on keyboards with Command and Option.
    public static readonly SettingsLabel InvalidShortcutWithCommand = new(name: "invalidShortcutWithCommand",
        text: "Use a function key, or a key with Command, Option, Control, or Shift.");

    /// Validation message for an unusable shortcut on keyboards with Ctrl and Alt.
    public static readonly SettingsLabel InvalidShortcutWithCtrl = new(name: "invalidShortcutWithCtrl",
        text: "Use a function key, or a key with Ctrl, Alt, or Shift.");

    /// Prompt shown inside a shortcut recorder while armed.
    public static readonly SettingsLabel TypeShortcut = new(name: "typeShortcut", text: "Type Shortcut");

    /// Tooltip on a shortcut recorder button.
    public static readonly SettingsLabel ShortcutRecorderHelp = new(name: "shortcutRecorderHelp",
        text: "Click, then press the new shortcut");

    /// Accessibility label on a shortcut recorder button.
    public static readonly SettingsLabel ShortcutForCommand = new(name: "shortcutForCommand", text: "Shortcut for %@");

    /// Empty search state for Shortcuts on Windows (Apple uses SwiftUI's ContentUnavailableView.search).
    public static readonly SettingsLabel NoResultsForQuery = new(name: "noResultsForQuery", text: "No Results for “%@”");

    /// Conflict message when one command holds the recorded shortcut.
    public static readonly SettingsLabel ShortcutAssignedSingle = new(name: "shortcutAssignedSingle",
        text: "%@ is assigned to %@. Replacing it will clear the shortcut from that command.");

    /// Conflict message when several commands hold the recorded shortcut.
    public static readonly SettingsLabel ShortcutAssignedMultiple = new(name: "shortcutAssignedMultiple",
        text: "%@ is assigned to %@. Replacing it will clear the shortcut from those commands.");

    // Feature Flags

    /// Shown when the engine's feature flags page cannot be displayed.
    public static readonly SettingsLabel FeatureFlagsUnavailable = new(name: "featureFlagsUnavailable",
        text: "Feature Flags Unavailable");

    /// Accessibility title for the embedded Chromium feature flags surface on Windows.
    public static readonly SettingsLabel ChromiumFeatureFlags = new(name: "chromiumFeatureFlags",
        text: "Chromium Feature Flags");

    // Resets

    /// The accessibility name and help of a row's reset, naming the row, as `OhmSettingRow` says it.
    public static readonly SettingsLabel ResetSettingToDefault = new(name: "resetSettingToDefault", text: "Reset %@ to default");

    /// The item of a row's menu that puts the row back, as `OhmSettingRow`'s context menu offers it.
    public static readonly SettingsLabel ResetToDefault = new(name: "resetToDefault", text: "Reset to Default");

    /// A group's one Reset on its header, as `OhmSettingsGroup` shows it.
    public static readonly SettingsLabel Reset = new(name: "reset", text: "Reset");

    /// The accessibility name of a group's Reset, naming the group, as `OhmSettingsGroup` says it.
    public static readonly SettingsLabel ResetGroupToDefaults = new(name: "resetGroupToDefaults", text: "Reset %@ to defaults");

    // Appearance

    /// A point measurement, as `OhmSettingSliderReadout.points` writes it.
    public static readonly SettingsLabel Points = new(name: "points", text: "%lld pt");

    /// A window border of no width, as the Window border slider names its zero.
    public static readonly SettingsLabel Borderless = new(name: "borderless", text: "Borderless");

    /// No dimming at all, as Dim Space colors in dark names its zero, and a
    /// Space's own choice to suggest no searches.
    public static readonly SettingsLabel Off = new(name: "off", text: "Off");

    /// Dimming all the way, as Dim Space colors in dark names its end.
    public static readonly SettingsLabel Full = new(name: "full", text: "Full");

    /// A sidebar that slides in no time, as Sidebar slide time names its zero.
    public static readonly SettingsLabel Snap = new(name: "snap", text: "Snap");

    /// None of a color, as Pinned fill, Selected tab glow, Color fill and Border name their zero.
    public static readonly SettingsLabel NoneOfColor = new(name: "noneOfColor", text: "None");

    /// All of a color, as those sliders name their end.
    public static readonly SettingsLabel Strong = new(name: "strong", text: "Strong");

    /// A hover with no tint, as Hover tint names its zero.
    public static readonly SettingsLabel Neutral = new(name: "neutral", text: "Neutral");

    /// A hover tinted all the way to the accent, as Hover tint names its end.
    public static readonly SettingsLabel Accent = new(name: "accent", text: "Accent");

    /// The smallest tab size.
    public static readonly SettingsLabel Thin = new(name: "thin", text: "Thin");

    /// A tab size below the standard.
    public static readonly SettingsLabel Compact = new(name: "compact", text: "Compact");

    /// The standard tab size.
    public static readonly SettingsLabel StandardSize = new(name: "standardSize", text: "Default");

    /// A tab size above the standard.
    public static readonly SettingsLabel Comfortable = new(name: "comfortable", text: "Comfortable");

    /// The largest tab size.
    public static readonly SettingsLabel Large = new(name: "large", text: "Large");

    /// A selected tab's paper with nothing showing through, as Selected tab opacity names its end.
    public static readonly SettingsLabel Opaque = new(name: "opaque", text: "Opaque");

    /// Shown beside the corner radius presets while the radius matches none of them, as `BrowserAppearancePresetPicker` does.
    public static readonly SettingsLabel CustomValue = new(name: "customValue", text: "Custom");

    /// The accessible name of the accent row's color well, as `BrowserAppearanceAccentRow` names it.
    public static readonly SettingsLabel CustomAccent = new(name: "customAccent", text: "Custom accent");

    /// The question asked before every Appearance choice goes back, as `BrowserLookAndFeelResetFooter` asks it.
    public static readonly SettingsLabel ResetLookAndFeelQuestion = new(name: "resetLookAndFeelQuestion",
        text: "Reset all Look and Feel settings?");

    /// What putting every Appearance choice back does, under that question.
    public static readonly SettingsLabel ResetLookAndFeelMessage = new(name: "resetLookAndFeelMessage",
        text: "Window, tab, address field, folder, and app icon choices return to their defaults.");

    /// The button that confirms putting every Appearance choice back.
    public static readonly SettingsLabel ResetAll = new(name: "resetAll", text: "Reset All");

    // A Space's Browsing and Privacy

    /// A Space's choice to follow the device's default, named in parentheses, as `BrowserSpaceBrowsingSection` says it.
    public static readonly SettingsLabel DefaultNamed = new(name: "defaultNamed", text: "Default (%@)");

    /// A Space that follows the device's search suggestions, which are on, as `BrowserSpaceSuggestionChoice` says it.
    public static readonly SettingsLabel DefaultOn = new(name: "defaultOn", text: "Default (On)");

    /// A Space that follows the device's search suggestions, which are off.
    public static readonly SettingsLabel DefaultOff = new(name: "defaultOff", text: "Default (Off)");

    /// A Space's own choice to suggest searches.
    public static readonly SettingsLabel On = new(name: "on", text: "On");

    /// The question asked before a shorter retention deletes older records, as `BrowserDataRetentionSettingsSection` asks it.
    public static readonly SettingsLabel RetentionShorteningQuestion = new(name: "retentionShorteningQuestion",
        text: "Permanently delete older records?");

    /// What a shorter retention deletes, naming the records and the time, under that question.
    public static readonly SettingsLabel RetentionShorteningMessage = new(name: "retentionShorteningMessage",
        text: "This immediately and permanently deletes %@ older than %@ in this Space, including synced copies. Downloaded files stay on disk.");

    /// The button that confirms a shorter retention, naming it.
    public static readonly SettingsLabel UseRetention = new(name: "useRetention", text: "Use %@");

    /// Under Separate Pinned Tabs while each Space of the group shows its own, naming the group's primary.
    public static readonly SettingsLabel OwnPinnedTabs = new(name: "ownPinnedTabs",
        text: "Each Space of %@’s group shows its own pinned tabs.");

    /// Under Separate Pinned Tabs while the group shows its primary's, naming the primary twice.
    public static readonly SettingsLabel SharedPinnedTabs = new(name: "sharedPinnedTabs",
        text: "Every Space of %@’s group shows %@’s pinned tabs.");

    /// The lock's switch where Windows Hello asks before a locked Space shows, as `BrowserSpaceLockMethod` names the Mac's.
    public static readonly SettingsLabel RequireWindowsHello = new(name: "requireWindowsHello", text: "Require Windows Hello");

    /// Shown under the lock's switch while it changes, as `BrowserSpaceAccessPolicySection` shows it.
    public static readonly SettingsLabel UpdatingSpaceProtection = new(name: "updatingSpaceProtection",
        text: "Updating Space protection…");

    // A Space's saved permissions, website data and clearing

    /// Shown where a Space has saved no choice for any site, as `BrowserSavedSitePermissionSection` says it.
    public static readonly SettingsLabel NoSavedPermissions = new(name: "noSavedPermissions", text: "No saved permissions");

    /// What a saved choice covers when it names one way of a capability, its title then the detail, as
    /// `SitePermissionRecordState.displayLabel` writes it.
    public static readonly SettingsLabel PermissionWithDetail = new(name: "permissionWithDetail", text: "%@ (%@)");

    /// The accessible name of a saved choice's menu, naming what it covers and the site, as `BrowserSitePermissionRecordRow` says it.
    public static readonly SettingsLabel PermissionForSite = new(name: "permissionForSite", text: "%@ for %@");

    /// What forgetting a Space's saved choices does, under the Reset All question.
    public static readonly SettingsLabel ResetPermissionsMessage = new(name: "resetPermissionsMessage",
        text: "Makes every site ask again in this Space");

    /// What forgetting the saved choices a group shares does, under the Reset All question.
    public static readonly SettingsLabel ResetGroupPermissionsMessage = new(name: "resetGroupPermissionsMessage",
        text: "Makes every site ask again in this Space and the others of its group");

    /// The placeholder and accessible name of the field that finds a site, as `BrowserWebsiteDataSection` names it.
    public static readonly SettingsLabel SearchWebsites = new(name: "searchWebsites", text: "Search Websites");

    /// Shown where no site keeps data in the Space and every engine listed its own.
    public static readonly SettingsLabel NoWebsiteData = new(name: "noWebsiteData", text: "No website data");

    /// The button that removes one site's data.
    public static readonly SettingsLabel Remove = new(name: "remove", text: "Remove");

    /// The accessible name of that button, naming the site, as `BrowserWebsiteDataRow` says it.
    public static readonly SettingsLabel RemoveDataForSite = new(name: "removeDataForSite", text: "Remove data for %@");

    /// Shown once a removal left something an engine could not clear.
    public static readonly SettingsLabel WebsiteDataNotAllRemoved = new(name: "websiteDataNotAllRemoved",
        text: "Some data couldn’t be removed");

    /// The button that asks before removing every site's data.
    public static readonly SettingsLabel RemoveAllEllipsis = new(name: "removeAllEllipsis", text: "Remove All…");

    /// Shown where an engine could not list its own sites.
    public static readonly SettingsLabel SomeSitesMissing = new(name: "someSitesMissing", text: "Some sites may be missing.");

    /// The accessible name of the website data's progress while the engines list the sites, which the Mac's
    /// `ProgressView` leaves unnamed.
    public static readonly SettingsLabel Loading = new(name: "loading", text: "Loading");

    /// The question asked before every site's data in a Space is removed, naming the Space.
    public static readonly SettingsLabel RemoveAllWebsiteDataQuestion = new(name: "removeAllWebsiteDataQuestion",
        text: "Remove all website data in “%@”?");

    /// What removing every site's data does, under that question.
    public static readonly SettingsLabel SignedOutOfSpace = new(name: "signedOutOfSpace",
        text: "You’ll be signed out of every site in this Space.");

    /// What removing the website data a group shares does, under that question.
    public static readonly SettingsLabel SignedOutOfGroup = new(name: "signedOutOfGroup",
        text: "You’ll be signed out of every site in this Space and the others of its group.");

    /// The button that confirms removing every site's data.
    public static readonly SettingsLabel RemoveAll = new(name: "removeAll", text: "Remove All");

    /// The menu of how far back clearing reaches, as `BrowserClearBrowsingDataSection` names it.
    public static readonly SettingsLabel TimeRange = new(name: "timeRange", text: "Time range");

    /// The button that asks before clearing what is chosen.
    public static readonly SettingsLabel ClearEllipsis = new(name: "clearEllipsis", text: "Clear…");

    /// The question asked before clearing what a Space browsed, naming the Space.
    public static readonly SettingsLabel ClearBrowsingDataQuestion = new(name: "clearBrowsingDataQuestion",
        text: "Clear browsing data in “%@”?");

    /// What clearing does, under that question: the range, then the categories as a list.
    public static readonly SettingsLabel ClearBrowsingDataMessage = new(name: "clearBrowsingDataMessage",
        text: "%@: %@. Other Spaces aren’t affected.");

    /// The button that confirms clearing.
    public static readonly SettingsLabel Clear = new(name: "clear", text: "Clear");

    /// The note after a Space's privacy while its group shares it, naming the group's primary, as
    /// `BrowserSpaceGroupSharingNote` says it.
    public static readonly SettingsLabel SharedBySubSpaces = new(name: "sharedBySubSpaces", text: "Shared by %@’s Sub-Spaces.");

    /// The engine build below the app version.
    public static readonly SettingsLabel ChromiumVersion = new(name: "chromiumVersion", text: "Chromium %@");

    /// The Settings sidebar’s search field.
    public static readonly SettingsLabel SearchSettings = new(name: "searchSettings", text: "Search settings");

    /// The control that starts arranging Spaces.
    public static readonly SettingsLabel ArrangeSpaces = new(name: "arrangeSpaces", text: "Arrange Spaces");

    /// The control that finishes arranging Spaces.
    public static readonly SettingsLabel DoneArrangingSpaces = new(name: "doneArrangingSpaces", text: "Done arranging Spaces");

    /// The control that creates a Space.
    public static readonly SettingsLabel AddSpace = new(name: "addSpace", text: "Add Space");

    /// The control that moves a Space earlier in the sidebar.
    public static readonly SettingsLabel MoveSpaceUp = new(name: "moveSpaceUp", text: "Move %@ up");

    /// The control that moves a Space later in the sidebar.
    public static readonly SettingsLabel MoveSpaceDown = new(name: "moveSpaceDown", text: "Move %@ down");

    /// The control that returns to a Settings subpage’s parent.
    public static readonly SettingsLabel BackToPage = new(name: "backToPage", text: "Back to %@");

    /// The group of Space ohms.
    public static readonly SettingsLabel SubSpaces = new(name: "subSpaces", text: "Sub-Spaces");

    /// The heading of a locked Space’s page.
    public static readonly SettingsLabel LockedSpace = new(name: "lockedSpace", text: "Locked");

    /// The directions on a locked Space’s page.
    public static readonly SettingsLabel UnlockSpaceSettings = new(name: "unlockSpaceSettings", text: "Unlock this Space to see its settings.");

    /// The unlock button while owner verification is pending.
    public static readonly SettingsLabel Authenticating = new(name: "authenticating", text: "Authenticating…");

    /// The accessible name of the button that unlocks a named Space.
    public static readonly SettingsLabel UnlockSpaceNamed = new(name: "unlockSpaceNamed", text: "Unlock %@");

    /// The button that unlocks a Space.
    public static readonly SettingsLabel UnlockSpace = new(name: "unlockSpace", text: "Unlock");

    /// The field that edits a Space’s name.
    public static readonly SettingsLabel SpaceName = new(name: "spaceName", text: "Space name");

    /// The Space page’s actions menu.
    public static readonly SettingsLabel SpaceActions = new(name: "spaceActions", text: "Space actions");

    /// The tabs of a Space’s Settings page.
    public static readonly SettingsLabel SpaceSettings = new(name: "spaceSettings", text: "Space settings");

    // Space downloads

    /// Where a Space's downloads land while it keeps the device's own folder,
    /// as `BrowserSpaceDownloadSettingsModel` names it.
    public static readonly SettingsLabel DownloadsFolder = new(name: "downloadsFolder", text: "Downloads");

    /// The button that chooses the folder a Space's downloads land in.
    public static readonly SettingsLabel ChooseFolder = new(name: "chooseFolder", text: "Choose Folder…");

    /// The button that sends a Space's downloads back to the device's own folder.
    public static readonly SettingsLabel UseDownloads = new(name: "useDownloads", text: "Use Downloads");

    /// The title of the system's folder chooser, naming the Space it chooses for.
    public static readonly SettingsLabel ChooseDownloadFolderFor = new(name: "chooseDownloadFolderFor",
        text: "Choose Download Folder for %@");

    // Search providers

    /// The button that adds a search provider, as `BrowserSearchProvidersSettingsSection` names it.
    public static readonly SettingsLabel AddProviderEllipsis = new(name: "addProviderEllipsis", text: "Add Provider…");

    /// The button that asks before the built-in providers go back to how they ship.
    public static readonly SettingsLabel RestoreDefaultsEllipsis = new(name: "restoreDefaultsEllipsis", text: "Restore Defaults…");

    /// The question asked before the built-in providers go back to how they ship.
    public static readonly SettingsLabel RestoreProvidersQuestion = new(name: "restoreProvidersQuestion",
        text: "Restore the built-in providers?");

    /// What restoring the built-in providers does, under that question.
    public static readonly SettingsLabel RestoreProvidersMessage = new(name: "restoreProvidersMessage",
        text: "Shortcuts and options you changed go back to how they ship. Providers you added stay.");

    /// The button that confirms restoring them.
    public static readonly SettingsLabel RestoreDefaults = new(name: "restoreDefaults", text: "Restore Defaults");

    /// The button that edits a provider the person added.
    public static readonly SettingsLabel EditEllipsis = new(name: "editEllipsis", text: "Edit…");

    /// The button that edits a built-in provider's shortcuts.
    public static readonly SettingsLabel EditShortcuts = new(name: "editShortcuts", text: "Edit Shortcuts…");

    /// A provider option's choice that follows the device's language and region.
    public static readonly SettingsLabel Automatic = new(name: "automatic", text: "Automatic");

    /// The title of the editor that adds a provider, as `BrowserSearchProviderEditor` names it.
    public static readonly SettingsLabel AddProvider = new(name: "addProvider", text: "Add Provider");

    /// The title of the editor of a provider the person added.
    public static readonly SettingsLabel EditProvider = new(name: "editProvider", text: "Edit Provider");

    /// The field of a provider's shortcuts.
    public static readonly SettingsLabel Shortcuts = new(name: "shortcuts", text: "Shortcuts");

    /// The button that gives a built-in provider back the shortcuts it ships with.
    public static readonly SettingsLabel UseBuiltInShortcuts = new(name: "useBuiltInShortcuts", text: "Use Built-In Shortcuts");

    /// How the shortcuts field takes several shortcuts.
    public static readonly SettingsLabel SeparateShortcutsWithCommas = new(name: "separateShortcutsWithCommas",
        text: "Separate shortcuts with commas.");

    /// The menu of what kind of provider the person adds.
    public static readonly SettingsLabel ProviderKind = new(name: "providerKind", text: "Kind");

    /// The field of a provider's name.
    public static readonly SettingsLabel ProviderName = new(name: "providerName", text: "Name");

    /// The field of the address a provider searches.
    public static readonly SettingsLabel SearchUrl = new(name: "searchUrl", text: "Search URL");

    /// The field of the address a provider suggests searches from.
    public static readonly SettingsLabel SuggestionsUrl = new(name: "suggestionsUrl", text: "Suggestions URL");

    /// What an empty field the person may leave empty says.
    public static readonly SettingsLabel Optional = new(name: "optional", text: "Optional");

    /// The well of a provider's color.
    public static readonly SettingsLabel ProviderColor = new(name: "providerColor", text: "Color");

    /// Where a provider's search address puts the words searched for, naming the placeholder.
    public static readonly SettingsLabel SearchWordsPlaceholder = new(name: "searchWordsPlaceholder",
        text: "Use %@ where the search words go.");

    /// The button that removes a provider the person added, in its editor.
    public static readonly SettingsLabel RemoveProvider = new(name: "removeProvider", text: "Remove Provider");

    /// The directions in Import & Export while any of its Spaces is locked.
    public static readonly SettingsLabel UnlockSpacesToExport = new(name: "unlockSpacesToExport",
        text: "Unlock these Spaces to export their tabs and history.");

    public static readonly SettingsLabel ImportedBrowserData =
        new(name: "importedBrowserData", text: "Imported %@.");
    public static readonly SettingsLabel ImportedOneHistoryEntry =
        new(name: "importedOneHistoryEntry", text: "%lld history entry");
    public static readonly SettingsLabel ImportedHistoryEntries =
        new(name: "importedHistoryEntries", text: "%lld history entries");

    public static IReadOnlyList<SettingsLabel> All { get; } = [
        Instant, Milliseconds, ClearLearnedChoicesQuestion, ClearLearnedChoicesMessage, ClearLearnedChoices,
        Customized, FilterListUpdateFailed, FilterListUpdating, FilterListNotYetUpdated, FilterListUpdateNow,
        FilterListAddress, AddFilterList, FilterListTooLarge, RemoveFilterList, CustomFilterListLimitReached,
        EnterHttpsAddress, Revert, Save, CustomFiltersTooLarge, SearchSites, NoBlockingSites, NoSitesFound,
        TurnOnBlockingForSite, SearchShortcuts, ResetAllEllipsis, CustomShortcut, ShortcutActions,
        ShortcutActionsForCommand, ShortcutAlreadyInUse, ReplaceExistingShortcut, ResetAllShortcutsQuestion,
        ResetAllShortcutsMessage, ResetOhmShortcuts, ShortcutGuidance, InvalidShortcutWithCommand,
        InvalidShortcutWithCtrl, TypeShortcut, ShortcutRecorderHelp, ShortcutForCommand, NoResultsForQuery,
        ShortcutAssignedSingle, ShortcutAssignedMultiple, FeatureFlagsUnavailable, ChromiumFeatureFlags,
        ResetSettingToDefault, ResetToDefault, Reset, ResetGroupToDefaults, Points, Borderless, Off, Full, Snap, NoneOfColor,
        Strong, Neutral, Accent, Thin, Compact, StandardSize, Comfortable, Large, Opaque, CustomValue, CustomAccent,
        ResetLookAndFeelQuestion, ResetLookAndFeelMessage, ResetAll, DefaultNamed, DefaultOn, DefaultOff, On,
        RetentionShorteningQuestion, RetentionShorteningMessage, UseRetention, OwnPinnedTabs, SharedPinnedTabs, RequireWindowsHello,
        UpdatingSpaceProtection, NoSavedPermissions, PermissionWithDetail, PermissionForSite, ResetPermissionsMessage,
        ResetGroupPermissionsMessage, SearchWebsites, NoWebsiteData, Remove, RemoveDataForSite, WebsiteDataNotAllRemoved,
        RemoveAllEllipsis, SomeSitesMissing, Loading, RemoveAllWebsiteDataQuestion, SignedOutOfSpace, SignedOutOfGroup, RemoveAll,
        TimeRange, ClearEllipsis, ClearBrowsingDataQuestion, ClearBrowsingDataMessage, Clear, SharedBySubSpaces,
        ChromiumVersion, SearchSettings, ArrangeSpaces, DoneArrangingSpaces, AddSpace, MoveSpaceUp, MoveSpaceDown,
        BackToPage, SubSpaces, LockedSpace, UnlockSpaceSettings, Authenticating, UnlockSpaceNamed, UnlockSpace,
        SpaceName, SpaceActions, SpaceSettings, DownloadsFolder, ChooseFolder, UseDownloads, ChooseDownloadFolderFor,
        AddProviderEllipsis, RestoreDefaultsEllipsis, RestoreProvidersQuestion, RestoreProvidersMessage, RestoreDefaults,
        EditEllipsis, EditShortcuts, Automatic, AddProvider, EditProvider, Shortcuts, UseBuiltInShortcuts,
        SeparateShortcutsWithCommas, ProviderKind, ProviderName, SearchUrl, SuggestionsUrl, Optional, ProviderColor,
        SearchWordsPlaceholder, RemoveProvider, UnlockSpacesToExport,
        ImportedBrowserData, ImportedOneHistoryEntry, ImportedHistoryEntries
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private SettingsLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
