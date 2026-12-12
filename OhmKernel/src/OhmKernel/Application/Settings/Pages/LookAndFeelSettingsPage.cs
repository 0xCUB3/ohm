using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Appearance settings, as the Mac's `BrowserLookAndFeelSettingsPane` shows
/// them: the preview where Settings has no live sidebar beside it, where the
/// address bar sits and how the Space switcher shows Spaces, then the choices
/// that change how Ohm reads and behaves in each group, the app icon, the
/// way to More Customization, which holds the fine tuning
/// (`BrowserAppearanceSetting.onPage` says which rows stay here), and Reset
/// All. Every group puts its rows back with one Reset, as the Mac's
/// `OhmSettingsGroup` does, and every row with a default resets on its own.
/// The rows of both pages are made by the helpers here, so a row reads and
/// resets the same wherever it stands.
internal sealed class LookAndFeelSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    /// Whether Space icons show as icons, which the sizing rows wait on.
    internal static readonly Func<SettingsPageContext, bool> ShowsSpaceIcons = context =>
        !context.Appearance.ShownSpaceIcons.ShowsDots;

    /// Whether the selected tab lies on paper, whose opacity and pin tint the
    /// person chooses; the material sets its own.
    internal static readonly Func<SettingsPageContext, bool> SelectionLiesOnPaper = context =>
        context.Appearance.Tabs.SelectedTabStyle.LiesOnPaper;

    /// Where the windows show a page's address, which the Address bar's cards
    /// choose and its Reset puts back.
    private static readonly SettingsRowDescription AddressBarCards =
        new SurfaceRowDescription(SettingsItem.AddressBarPlacement, SettingsSurface.AddressBarPlacement) {
            Reset = new SettingsRowReset(
                isDefault: context => context.Appearance.AddressBarPlacement == DeviceAppearance.Default.AddressBarPlacement,
                restoring: _ => new ChooseAddressBarPlacement(DeviceAppearance.Default.AddressBarPlacement))
        };

    /// How the Space switcher shows Spaces, which the Space icons' cards
    /// choose; its Reset leaves the choice unmade again, as the Mac's does.
    private static readonly SettingsRowDescription SpaceIconCards =
        new SurfaceRowDescription(SettingsItem.SpaceIconDisplay, SettingsSurface.SpaceIconDisplay) {
            Reset = new SettingsRowReset(isDefault: context => context.Appearance.SpaceIcons is null,
                restoring: _ => new RestoreSpaceIconDisplay())
        };

    /// The accent tabs and the address field wear: each Space's, until the
    /// person picks one, which its reset lets go of.
    private static readonly SettingsRowDescription AccentRow =
        new SurfaceRowDescription(SettingsItem.FollowsSpaceAccent, SettingsSurface.AppearanceAccent) {
            Reset = new SettingsRowReset(
                isDefault: context => (context.Appearance.Tabs.Color ?? context.Appearance.Address.Color) is null,
                restoring: _ => new SetAppearanceAccent(Value: null))
        };

    /// Which sidebar rows preview themselves, under the heading the platform
    /// gives the group.
    private static readonly IReadOnlyList<SettingsRowDescription> PreviewRows = [
        Switch(SettingsItem.PreviewsTabsOnHover, AppearanceSwitch.PreviewsTabsOnHover),
        Switch(SettingsItem.PreviewsFoldersOnHover, AppearanceSwitch.PreviewsFoldersOnHover)
    ];

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.LookAndFeelPreview, [
            new SurfaceRowDescription(SettingsItem.LookAndFeelPreview, SettingsSurface.LookAndFeelPreview)
        ], offered: context => context.Platform.Appearance.DrawsPreview),
        new(SettingsSection.AddressBar, [AddressBarCards], offersReset: true),
        new(SettingsSection.SpaceIcons, [SpaceIconCards], offersReset: true),
        new(SettingsSection.Window, [
            Switch(SettingsItem.SidebarOnRight, AppearanceSwitch.SidebarOnRight),
            AccentRow,
            Segments(SettingsItem.AppearanceMode, AppearanceMode.All, appearance => appearance.Mode,
                mode => new SettingsAppearanceModeText(mode), mode => new ChooseAppearanceMode(mode),
                offered: context => context.Platform.Appearance.OffersDesktopWindowChoices),
            Switch(SettingsItem.AnimatesSpacePages, AppearanceSwitch.AnimatesSpacePages),
            new NumberRowDescription(SettingsItem.SidebarRevealDelay, AppearanceNumber.SidebarRevealDelay, SettingsReadout.Milliseconds,
                offered: context => context.Platform.Appearance.OffersDesktopWindowChoices),
            new NumberRowDescription(SettingsItem.SidebarSlideLength, AppearanceNumber.SidebarSlideLength,
                SettingsReadout.MillisecondsOrSnap, offered: context => context.Platform.Appearance.OffersDesktopWindowChoices),
            Switch(SettingsItem.RevealsSidebarInFullScreen, AppearanceSwitch.RevealsSidebarInFullScreen,
                offered: context => context.Platform.Appearance.OffersDesktopWindowChoices),
            Switch(SettingsItem.RevealsSidebarOnSpaceShortcut, AppearanceSwitch.RevealsSidebarOnSpaceShortcut,
                offered: context => context.Platform.Sidebar.RevealsOnSpaceShortcut)
        ], offersReset: true),
        new(SettingsSection.TabsAndPins, [
            CornerRadiusPresets(),
            new NumberRowDescription(SettingsItem.TabSize, AppearanceNumber.TabSize, SettingsReadout.TabSize),
            Segments(SettingsItem.SidebarSpacing, SidebarSpacing.All, appearance => appearance.SidebarSpacing,
                spacing => new SettingsSidebarSpacingText(spacing), spacing => new ChooseSidebarSpacing(spacing)),
            Menu(SettingsItem.PinLayout, PinLayout.All, appearance => appearance.PinLayout, layout => new SettingsPinLayoutText(layout),
                layout => new ChoosePinLayout(layout)),
            Switch(SettingsItem.UsesWebsitePinColor, AppearanceSwitch.UsesWebsitePinColor),
            Switch(SettingsItem.DimsUnloadedTabs, AppearanceSwitch.DimsUnloadedTabs)
        ], offersReset: true),
        new(SettingsSection.TabStatus, [
            Segments(SettingsItem.TabStatusStyle, TabStatusStyle.All, appearance => appearance.Tabs.StatusStyle,
                style => new SettingsTabStatusStyleText(style), style => new ChooseTabStatusStyle(style),
                offered: context => context.Platform.Appearance.DrawsTabStatusStyles)
        ], offersReset: true),
        new(SettingsSection.AddressField, [
            Segments(SettingsItem.AddressDisplay, AddressDisplay.All, appearance => appearance.Address.Display,
                display => new SettingsAddressDisplayText(display), display => new ChooseAddressDisplay(display),
                offered: context => context.Platform.Appearance.StylesAddressField),
            Switch(SettingsItem.TintsPaletteWithSpaceAccent, AppearanceSwitch.TintsPaletteWithSpaceAccent,
                offered: context => context.Platform.Appearance.StylesAddressField),
            Switch(SettingsItem.ShowsCopyUrlButton, AppearanceSwitch.ShowsCopyUrlButton,
                offered: context => context.Platform.Appearance.OffersCopyUrlButton),
            new SwitchRowDescription(SettingsItem.CleansCopiedLinks, LinkBehavior.CleansCopiedLinks) {
                Reset = new SettingsRowReset(
                    isDefault: context => LinkBehavior.CleansCopiedLinks.IsOn(context.Links)
                        == LinkBehavior.CleansCopiedLinks.IsOn(LinkPreferences.Default),
                    restoring: _ => new SetLinkBehavior(LinkBehavior.CleansCopiedLinks,
                        LinkBehavior.CleansCopiedLinks.IsOn(LinkPreferences.Default)))
            }
        ], footnotes: [SettingsFootnote.SuperCopy], offersReset: true),
        new(SettingsSection.Folders, [
            Switch(SettingsItem.FoldersIconOnly, AppearanceSwitch.FoldersIconOnly,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups),
            Switch(SettingsItem.FoldersShowTabCounts, AppearanceSwitch.FoldersShowTabCounts,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups)
        ], offersReset: true),
        new(SettingsSection.Groups, [
            Switch(SettingsItem.GroupsShowTabCounts, AppearanceSwitch.GroupsShowTabCounts,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups)
        ], offersReset: true),
        new(SettingsSection.HoverPreviews, PreviewRows, offered: context => !context.Platform.Sidebar.HoldsToPreviewTabs, offersReset: true),
        new(SettingsSection.HoldPreviews, PreviewRows, offered: context => context.Platform.Sidebar.HoldsToPreviewTabs, offersReset: true),
        new(SettingsSection.Page, [DefaultPageZoom()], offered: context => context.Platform.Pages.StartsAtDefaultZoom,
            offersReset: true),
        new(SettingsSection.AppIcon, [new SurfaceRowDescription(SettingsItem.AppIcon, SettingsSurface.AppIcon)],
            offered: context => context.Platform.Appearance.ChangesAppIcon),
        new(SettingsSection.MoreCustomization, [
            new DestinationRowDescription(SettingsItem.MoreCustomization, () => SettingsDestination.MoreCustomization)
        ]),
        new(SettingsSection.LookAndFeelReset, [
            new ActionRowDescription(SettingsItem.ResetLookAndFeel, _ => new SettingsConfirmedCommit(
                new SettingsLabelText(SettingsLabel.ResetLookAndFeelQuestion),
                new SettingsLabelText(SettingsLabel.ResetLookAndFeelMessage),
                new SettingsLabelText(SettingsLabel.ResetAll), IsDestructive: true, new ResetDeviceAppearance()), standsAtEnd: true)
        ], footnotes: [SettingsFootnote.LookAndFeelStaysOnDevice])
    ];

    #endregion

    #region Actions - Rows

    /// The switch of one of the device's appearance choices, which resets to
    /// its standard, as the Mac's `OhmSettingRow` does.
    internal static SwitchRowDescription Switch(SettingsItem item, AppearanceSwitch choice,
        Func<SettingsPageContext, bool>? offered = null, Func<SettingsPageContext, bool>? enabled = null) =>
        new(item, choice, offered, enabled) {
            Reset = new SettingsRowReset(isDefault: context => choice.IsOn(context.Appearance) == choice.Standard,
                restoring: _ => new SetAppearanceSwitch(choice, choice.Standard))
        };

    /// A choice among `options` shown side by side, of which `chosen` reads
    /// the one the device holds and `choosing` makes the intent that chooses
    /// one; it resets to the one a device starts with.
    internal static SegmentedChoiceRowDescription<TOption> Segments<TOption>(SettingsItem item, IReadOnlyList<TOption> options,
        Func<DeviceAppearance, TOption> chosen, Func<TOption, SettingsText> title, Func<TOption, Intent> choosing,
        Func<SettingsPageContext, bool>? offered = null) where TOption : class =>
        new(item, options: _ => options, isSelected: (context, option) => Equals(chosen(context.Appearance), option), title: title,
            choosing: (_, option) => choosing(option), offered: offered) {
            Reset = Restoring(chosen, choosing)
        };

    /// A choice among `options` from a menu, read, chosen and reset as
    /// `Segments` does.
    internal static MenuChoiceRowDescription<TOption> Menu<TOption>(SettingsItem item, IReadOnlyList<TOption> options,
        Func<DeviceAppearance, TOption> chosen, Func<TOption, SettingsText> title, Func<TOption, Intent> choosing,
        Func<SettingsPageContext, bool>? offered = null) where TOption : class =>
        new(item, options: _ => options, isSelected: (context, option) => Equals(chosen(context.Appearance), option), title: title,
            choosing: (_, option) => choosing(option), offered: offered) {
            Reset = Restoring(chosen, choosing)
        };

    /// The reset of a choice: the device holds its default while `chosen`
    /// reads what a device starts with, which `choosing` chooses again.
    private static SettingsRowReset Restoring<TOption>(Func<DeviceAppearance, TOption> chosen, Func<TOption, Intent> choosing)
        where TOption : class =>
        new(isDefault: context => Equals(chosen(context.Appearance), chosen(DeviceAppearance.Default)),
            restoring: _ => choosing(chosen(DeviceAppearance.Default)));

    /// The corner radius as named presets side by side, the one within reach
    /// of the radius chosen, "Custom" beside them while none is, and a reset
    /// to the standard radius, as the Mac's `BrowserAppearancePresetPicker`.
    private static SettingsRowDescription CornerRadiusPresets() {
        static CornerRadiusPreset? Matching(SettingsPageContext context) => CornerRadiusPreset.All.FirstOrDefault(preset =>
            Math.Abs(preset.Radius - context.Appearance.CornerRadius) <= CornerRadiusPreset.Tolerance);
        var number = AppearanceNumber.CornerRadius;
        return new SegmentedChoiceRowDescription<CornerRadiusPreset>(SettingsItem.CornerRadius,
            options: _ => CornerRadiusPreset.All,
            isSelected: (context, preset) => Matching(context) == preset,
            title: preset => new SettingsCornerRadiusPresetText(preset),
            choosing: (_, preset) => new ChooseCornerRadius(preset),
            offered: context => context.Platform.Sidebar.ShapesCorners) {
            Note = context => Matching(context) is null ? new SettingsLabelText(SettingsLabel.CustomValue) : null,
            Reset = new SettingsRowReset(isDefault: context => number.Value(context.Appearance) == number.Standard,
                restoring: _ => new SetAppearanceNumber(number, number.Standard))
        };
    }

    /// The zoom every page starts at, from the levels the zoom commands step
    /// through with a level saved before them among them, as the Mac's
    /// `BrowserDefaultPageZoomSettingsSection`, resetting to the standard zoom.
    private static SettingsRowDescription DefaultPageZoom() {
        static bool Matches(double level, double zoom) => Math.Abs(level - zoom) <= PageZoomStep.Tolerance;
        double standard = PagePreferences.Default.DefaultZoom;
        return new MenuChoiceRowDescription<double>(SettingsItem.DefaultPageZoom,
            options: context => PageZoomStep.Levels.Any(level => Matches(level, context.Pages.DefaultZoom))
                ? PageZoomStep.Levels
                : [.. PageZoomStep.Levels.Append(context.Pages.DefaultZoom).Order()],
            isSelected: (context, level) => Matches(level, context.Pages.DefaultZoom),
            title: level => new SettingsNumberText(level, NumberTextStyle.WholePercent),
            choosing: (_, level) => new SetDefaultPageZoom(level)) {
            Reset = new SettingsRowReset(isDefault: context => Matches(standard, context.Pages.DefaultZoom),
                restoring: _ => new SetDefaultPageZoom(standard))
        };
    }

    #endregion
}
