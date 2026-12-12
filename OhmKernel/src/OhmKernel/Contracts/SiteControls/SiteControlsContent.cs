namespace OhmKernel.Contracts;

/// What a window can show for one page of Site Controls.
public sealed record SiteControlsContent(SiteControlTarget Target, SettingsText Heading, string? Host,
    SiteConnectionReading Connection, SiteBlockingReading? Blocking, IReadOnlyList<PanelPermissionReading> Permissions,
    IReadOnlyList<SiteControlActionReading> Actions, IReadOnlyList<SiteControlDataAction> DataActions,
    StoreListingInstall? Install, bool ShowsExtensions, SiteControlNavigation Navigation);

/// The extension ID named by the address, when it is a listing.
public sealed record StoreListingMatch(string? ExtensionId);

/// A document revision published alongside the Windows page's live state.
public sealed record SiteControlDocument(Guid WindowId, long Revision, SiteOrigin? Origin,
    SiteConnectionReading WithoutCertificate, SiteConnectionReading WithCertificate, bool IsErrorPage = false,
    string? ListingExtensionId = null);

/// The site's blocking switch and its label.
public sealed record SiteBlockingReading(SettingsText Title, SettingsText AccessibilityTitle, SettingsSwitchControl Switch);

/// The current selection and the menu that offers changes for this permission.
public sealed record PanelPermissionReading(SitePermission Permission, SettingsText Selection,
    SettingsText AccessibilityTitle, SiteControlsPermissionMenu Menu);

/// The Settings control and result labels for one site-data erasure.
public sealed record SiteControlDataAction(SettingsText Title, string? Symbol, ClearPageSiteData Request, SiteControlLabel? Subtitle);

/// An install offer for the extension this document lists.
public sealed record StoreListingInstall(SettingsText Title, SiteControlTarget Target, string ExtensionId);

/// The words and allowance of a blocked-pop-up indication.
public sealed record BlockedPopupNotice(SettingsText Title, SettingsText Guidance, SettingsText TriggerTitle,
    SettingsText? AllowTitle, SettingsText? AllowAccessibilityTitle, SettingsText? AllowHint, string Symbol);

/// A localized Site Controls label with no arguments.
public sealed record SiteControlLabelText(SiteControlLabel Label) : SettingsText;

/// A Site Controls label with a page-supplied argument.
public sealed record SiteControlNamedText(SiteControlLabel Label, string Argument) : SettingsText;

/// A Site Controls label with one localized argument.
public sealed record SiteControlNestedText(SiteControlLabel Label, SettingsText Argument) : SettingsText;

/// A Site Controls label composed from two localized readings.
public sealed record SiteControlPairText(SiteControlLabel Label, SettingsText First, SettingsText Second) : SettingsText;

/// The main connection reading.
[LocalizedSource(nameof(PageSecurity.Title))]
public sealed record SiteControlSecurityTitle(PageSecurity Security) : SettingsText;

/// The reason a connection has a warning.
[LocalizedSource(nameof(PageSecurity.Detail), Fallback = nameof(PageSecurity.Title))]
public sealed record SiteControlSecurityDetail(PageSecurity Security) : SettingsText;

/// The permission name.
[LocalizedSource(nameof(SitePermission.Title))]
public sealed record SiteControlPermissionTitle(SitePermission Permission) : SettingsText;

/// What the site receives by default.
[LocalizedSource(nameof(SitePermission.AskTitle))]
public sealed record SiteControlPermissionAsk(SitePermission Permission) : SettingsText;

/// The person's saved decision.
[LocalizedSource(nameof(SitePermissionDecision.Title))]
public sealed record SiteControlDecisionTitle(SitePermissionDecision Decision) : SettingsText;

/// The quick action name.
[LocalizedSource(nameof(SiteControlAction.Title))]
public sealed record SiteControlActionTitle(SiteControlAction Action) : SettingsText;

/// The quick action's compact name.
[LocalizedSource(nameof(SiteControlAction.ShortTitle))]
public sealed record SiteControlActionShortTitle(SiteControlAction Action) : SettingsText;

/// The title of one category's site-data action.
[LocalizedSource(nameof(BrowsingDataCategory.ClearSiteTitle), Fallback = nameof(BrowsingDataCategory.Title))]
public sealed record SiteControlDataTitle(BrowsingDataCategory Category) : SettingsText;

/// The blocked or allowed title of a pop-up indication.
[LocalizedSource(nameof(BlockedPopupStatus.Heading))]
public sealed record SiteControlPopupTitle(BlockedPopupStatus Status) : SettingsText;

/// The address button's localized notice for this site.
[LocalizedSource(nameof(BlockedPopupStatus.TriggerTitle))]
public sealed record SiteControlPopupTriggerText(BlockedPopupStatus Status, string Host) : SettingsText;

/// The blocked notice's site or the allowed notice's retry instruction.
[LocalizedSource(nameof(BlockedPopupStatus.RetryGuidance), Fallback = nameof(BlockedPopupStatus.Heading))]
public sealed record SiteControlPopupGuidance(BlockedPopupStatus Status) : SettingsText;
