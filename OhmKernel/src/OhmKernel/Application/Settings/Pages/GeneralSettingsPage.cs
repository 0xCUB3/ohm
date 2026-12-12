using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// General settings, as the Mac's `BrowserGeneralSettingsPane` shows them:
/// whether Ohm is the default browser, how a launch starts and the Space it
/// opens, a phone's floating sidebar, page translation, spelling, picture in
/// picture, the developer toolbar and quitting.
internal sealed class GeneralSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    /// Pages translate through the system's own translation, and only on an
    /// engine that translates.
    private static readonly Func<SettingsPageContext, bool> Translates = context =>
        context.Platform.Pages.SupportsTranslation && context.Offers(EngineCapability.Translation);

    /// A page translates without being asked only where the system can.
    private static readonly Func<SettingsPageContext, bool> TranslatesAutomatically = context =>
        Translates(context) && context.Offers(OperatingSystemFeature.AutomaticTranslation);

    private static readonly Func<SettingsPageContext, bool> CustomPictureInPicture = context =>
        context.Platform.Pages.UsesCustomPictureInPictureWindow;

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.DefaultBrowser, [new SurfaceRowDescription(SettingsItem.DefaultBrowser, SettingsSurface.DefaultBrowser)]),
        new(SettingsSection.Startup, [
            new MenuChoiceRowDescription<StartupBehavior>(SettingsItem.StartupBehavior,
                options: _ => [StartupBehavior.LastActiveTab, StartupBehavior.ShowStartPage],
                isSelected: (context, behavior) => context.Preferences.Startup == behavior,
                title: behavior => new SettingsStartupBehaviorText(behavior),
                choosing: (context, behavior) => new ChooseStartupBehavior(context.PreferencesWorkspaceId, behavior),
                offered: context => !context.Platform.SupportsStartingOnNewTab),
            new SwitchRowDescription(SettingsItem.StartsOnNewTab,
                isOn: context => context.Preferences.Startup.OpensNewTab,
                setting: (context, on) => new ChooseStartupBehavior(context.PreferencesWorkspaceId,
                    on ? StartupBehavior.NewTab : StartupBehavior.ShowStartPage),
                offered: context => context.Platform.SupportsStartingOnNewTab),
            new MenuChoiceRowDescription<SpaceState>(SettingsItem.DefaultSpace,
                options: context => context.Spaces,
                isSelected: (context, space) => space.Id == context.LaunchSpaceId,
                title: space => new SettingsLiteralText(space.Settings.Name),
                choosing: (context, space) => new SetDefaultSpace(context.WorkspaceId, space.Id),
                icon: space => space.MenuIcon)
        ]),
        new(SettingsSection.Sidebar, [new SwitchRowDescription(SettingsItem.AllowsFloatingSidebar, AppearanceSwitch.AllowsFloatingSidebar)],
            offered: context => context.Platform.Sidebar.SupportsCompactFloating),
        new(SettingsSection.Translation, [
            new SwitchRowDescription(SettingsItem.OffersTranslation, AppPreferenceSwitch.OffersTranslation),
            new SwitchRowDescription(SettingsItem.AutomaticallyTranslates, AppPreferenceSwitch.AutomaticallyTranslates,
                offered: TranslatesAutomatically)
        ], offered: Translates),
        new(SettingsSection.TranslationLanguages,
            [new SurfaceRowDescription(SettingsItem.TranslationLanguages, SettingsSurface.TranslationLanguages)],
            footnotes: [SettingsFootnote.TranslationLanguagesInSystemSettings, SettingsFootnote.TranslationLanguagesInTranslateApp],
            offered: context => TranslatesAutomatically(context) && context.Preferences.AutomaticallyTranslates),
        new(SettingsSection.Webpages, [new SwitchRowDescription(SettingsItem.ChecksSpelling, AppPreferenceSwitch.ChecksSpelling)],
            footnotes: [SettingsFootnote.SpellingAppliesAfterRestart], offered: context => context.Platform.Pages.SupportsSpellChecking),
        new(SettingsSection.PictureInPicture, [
            new SurfaceRowDescription(SettingsItem.PictureInPicturePreview, SettingsSurface.PictureInPicturePreview,
                offered: CustomPictureInPicture),
            new SwitchRowDescription(SettingsItem.ShowsPictureInPictureBorder, AppearanceSwitch.ShowsPictureInPictureBorder,
                offered: CustomPictureInPicture),
            new SwitchRowDescription(SettingsItem.UsesSquarePictureInPictureCorners, AppearanceSwitch.UsesSquarePictureInPictureCorners,
                offered: CustomPictureInPicture),
            new SwitchRowDescription(SettingsItem.AutomaticallyEntersPictureInPicture, AppPreferenceSwitch.AutomaticallyEntersPictureInPicture),
            new SwitchRowDescription(SettingsItem.FloatsVideoOnAppSwitch, AppPreferenceSwitch.FloatsVideoOnAppSwitch,
                offered: CustomPictureInPicture),
            new SwitchRowDescription(SettingsItem.FloatsVideoOnDesktopSwitch, AppPreferenceSwitch.FloatsVideoOnDesktopSwitch,
                offered: CustomPictureInPicture),
            new SwitchRowDescription(SettingsItem.FloatsMutedVideo, AppPreferenceSwitch.FloatsMutedVideo),
            new SwitchRowDescription(SettingsItem.RedocksVideoOnFocus, AppPreferenceSwitch.RedocksVideoOnFocus)
        ], offered: context => context.Platform.Pages.SupportsAutomaticPictureInPicture),
        new(SettingsSection.Developer, [
            new SwitchRowDescription(SettingsItem.AutomaticallyShowsDeveloperToolbar, AppPreferenceSwitch.AutomaticallyShowsDeveloperToolbar)
        ], footnotes: [SettingsFootnote.LocalPages], offered: context => context.Platform.SupportsDeveloperToolbar),
        new(SettingsSection.Quitting, [new SwitchRowDescription(SettingsItem.ConfirmsQuit, AppPreferenceSwitch.ConfirmsQuit)],
            offered: context => context.Platform.SupportsQuitConfirmation)
    ];

    #endregion
}
