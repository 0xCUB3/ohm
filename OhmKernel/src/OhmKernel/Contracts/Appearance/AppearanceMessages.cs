namespace OhmKernel.Contracts;

#region Records

/// How tabs and pins look on every Space on this device, as the Mac's
/// `BrowserTabAppearance`. `Color` is the accent selected tabs and pins wear,
/// or null where they follow each Space's.
public sealed record TabAppearance(TabBorderScope Borders, bool OutlinesSelectedTabs, SelectedTabStyle SelectedTabStyle,
    double SelectedTabOpacity, bool TintsSelectedPins, bool UsesWebsitePinColor, bool DimsUnloadedTabs, double PinFill,
    double PinGlow, double HoverFill, BrandColor? Color, TabStatusStyle StatusStyle, bool ShowsAudioVisualizer);

/// How the address field and the command palette look on every Space on this
/// device, as the Mac's `BrowserAddressAppearance`. `Color` is the accent the
/// field wears, or null where it follows each Space's.
public sealed record AddressAppearance(double Fill, double Border, bool UsesAccentWhenEditing, bool AnimatesIntoCommandPalette,
    bool TintsPaletteWithSpaceAccent, bool ShowsCopyUrlButton, AddressDisplay Display, BrandColor? Color);

/// How folders read in every Space on this device. A Space's own folder color
/// travels with its branding.
public sealed record FolderAppearance(bool AlwaysVisible, bool ShowsTabCounts, bool ShowsBorders, bool IconOnly, bool TintsTitle);

/// How groups read in every Space on this device. By default a group shows
/// its name alone and lights up with its tabs on hover.
public sealed record GroupAppearance(bool AlwaysVisible, bool ShowsTabCounts, bool ShowsBorders, bool TintsTitle);

#endregion

#region Changes

/// This device's appearance changed, or a platform starting asked for it.
public sealed record DeviceAppearanceChanged(DeviceAppearance Appearance) : Change;

#endregion
