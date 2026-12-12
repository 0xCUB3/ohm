using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// More Customization, the fine tuning Appearance leaves out, as the Mac's
/// `BrowserLookAndFeelSettingsPane` shows it under its More Customization
/// header: each group's rows that `BrowserAppearanceSetting.onPage` does not
/// keep on the page, in the page's order. Space icon sizing shows while Space
/// icons are icons. Each group's Reset puts back only the rows shown here, as
/// the Mac's filtered groups do.
internal sealed class MoreCustomizationSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.SpaceIcons, [
            new SwitchRowDescription(SettingsItem.FitsSpaceIcons,
                isOn: context => context.Appearance.SpaceIconSizing.FitsStrip,
                setting: (_, fits) => new ChooseSpaceIconSizing(SpaceIconSizing.All.First(sizing => sizing.FitsStrip == fits)),
                offered: LookAndFeelSettingsPage.ShowsSpaceIcons) {
                Reset = new SettingsRowReset(
                    isDefault: context => context.Appearance.SpaceIconSizing == DeviceAppearance.Default.SpaceIconSizing,
                    restoring: _ => new ChooseSpaceIconSizing(DeviceAppearance.Default.SpaceIconSizing))
            },
            new NumberRowDescription(SettingsItem.SpaceIconScale, AppearanceNumber.SpaceIconScale, SettingsReadout.Percent,
                offered: LookAndFeelSettingsPage.ShowsSpaceIcons,
                enabled: context => !context.Appearance.SpaceIconSizing.FitsStrip)
        ], offersReset: true),
        new(SettingsSection.Window, [
            new NumberRowDescription(SettingsItem.WindowBorderWidth, AppearanceNumber.WindowBorderWidth,
                SettingsReadout.PointsOrBorderless),
            new NumberRowDescription(SettingsItem.SurfaceMaterial,
                value: context => context.Appearance.SurfaceMaterial.Position,
                minimum: 0, maximum: SurfaceMaterial.All.Count - 1, step: 1, standard: DeviceAppearance.Default.SurfaceMaterial.Position,
                SettingsReadout.Material, new SettingsSurfaceMaterialTarget(),
                offered: context => context.Platform.Sidebar.DrawsSurfaceMaterial),
            LookAndFeelSettingsPage.Menu(SettingsItem.SurfaceTone, SurfaceTone.All, appearance => appearance.SurfaceTone,
                tone => new SettingsSurfaceToneText(tone), tone => new ChooseSurfaceTone(tone),
                offered: context => context.Platform.Sidebar.DrawsSurfaceMaterial),
            new NumberRowDescription(SettingsItem.DarkSpaceDimming, AppearanceNumber.DarkSpaceDimming, SettingsReadout.PercentOffToFull,
                offered: context => context.Platform.Appearance.OffersDesktopWindowChoices),
            new NumberRowDescription(SettingsItem.SidebarRevealWidth, AppearanceNumber.SidebarRevealWidth, SettingsReadout.Points,
                offered: context => context.Platform.Appearance.OffersDesktopWindowChoices)
        ], offersReset: true),
        new(SettingsSection.TabsAndPins, [
            LookAndFeelSettingsPage.Switch(SettingsItem.PinsFillRow, AppearanceSwitch.PinsFillRow),
            LookAndFeelSettingsPage.Segments(SettingsItem.TabBorders, TabBorderScope.All, appearance => appearance.Tabs.Borders,
                scope => new SettingsTabBorderScopeText(scope), scope => new ChooseTabBorders(scope),
                offered: context => context.Platform.Appearance.DrawsTabColorTreatments),
            LookAndFeelSettingsPage.Switch(SettingsItem.OutlinesSelectedTabs, AppearanceSwitch.OutlinesSelectedTabs,
                offered: context => context.Platform.Appearance.DrawsTabColorTreatments),
            LookAndFeelSettingsPage.Segments(SettingsItem.SelectedTabStyle, SelectedTabStyle.All,
                appearance => appearance.Tabs.SelectedTabStyle, style => new SettingsSelectedTabStyleText(style),
                style => new ChooseSelectedTabStyle(style)),
            new NumberRowDescription(SettingsItem.SelectedTabOpacity, AppearanceNumber.SelectedTabOpacity,
                SettingsReadout.PercentOrOpaque, enabled: LookAndFeelSettingsPage.SelectionLiesOnPaper),
            LookAndFeelSettingsPage.Switch(SettingsItem.TintsSelectedPins, AppearanceSwitch.TintsSelectedPins,
                enabled: LookAndFeelSettingsPage.SelectionLiesOnPaper),
            new NumberRowDescription(SettingsItem.PinFill, AppearanceNumber.PinFill, SettingsReadout.PercentNoneToStrong,
                offered: context => context.Platform.Appearance.DrawsTabColorTreatments),
            new NumberRowDescription(SettingsItem.PinGlow, AppearanceNumber.PinGlow, SettingsReadout.PercentNoneToStrong,
                offered: context => context.Platform.Appearance.DrawsTabColorTreatments),
            new NumberRowDescription(SettingsItem.HoverFill, AppearanceNumber.HoverFill, SettingsReadout.PercentNeutralToAccent,
                offered: context => context.Platform.Appearance.DrawsTabColorTreatments)
        ], offersReset: true),
        new(SettingsSection.TabStatus, [
            LookAndFeelSettingsPage.Switch(SettingsItem.ShowsAudioVisualizer, AppearanceSwitch.ShowsAudioVisualizer,
                offered: context => context.Platform.Appearance.DrawsTabStatusStyles)
        ], offersReset: true),
        new(SettingsSection.AddressField, [
            new NumberRowDescription(SettingsItem.AddressFill, AppearanceNumber.AddressFill, SettingsReadout.PercentNoneToStrong,
                offered: context => context.Platform.Appearance.StylesAddressField),
            new NumberRowDescription(SettingsItem.AddressBorder, AppearanceNumber.AddressBorder, SettingsReadout.PercentNoneToStrong,
                offered: context => context.Platform.Appearance.StylesAddressField),
            LookAndFeelSettingsPage.Switch(SettingsItem.UsesAccentWhenEditing, AppearanceSwitch.UsesAccentWhenEditing,
                offered: context => context.Platform.Appearance.StylesAddressField),
            LookAndFeelSettingsPage.Switch(SettingsItem.AnimatesIntoCommandPalette, AppearanceSwitch.AnimatesIntoCommandPalette)
        ], offersReset: true),
        new(SettingsSection.Folders, [
            LookAndFeelSettingsPage.Switch(SettingsItem.FoldersTintTitle, AppearanceSwitch.FoldersTintTitle,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups),
            LookAndFeelSettingsPage.Switch(SettingsItem.FoldersAlwaysVisible, AppearanceSwitch.FoldersAlwaysVisible,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups),
            LookAndFeelSettingsPage.Switch(SettingsItem.FoldersShowBorders, AppearanceSwitch.FoldersShowBorders,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups)
        ], offersReset: true),
        new(SettingsSection.Groups, [
            LookAndFeelSettingsPage.Switch(SettingsItem.GroupsTintTitle, AppearanceSwitch.GroupsTintTitle,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups),
            LookAndFeelSettingsPage.Switch(SettingsItem.GroupsAlwaysVisible, AppearanceSwitch.GroupsAlwaysVisible,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups),
            LookAndFeelSettingsPage.Switch(SettingsItem.GroupsShowBorders, AppearanceSwitch.GroupsShowBorders,
                offered: context => context.Platform.Appearance.StylesFoldersAndGroups)
        ], offersReset: true)
    ];

    #endregion
}
