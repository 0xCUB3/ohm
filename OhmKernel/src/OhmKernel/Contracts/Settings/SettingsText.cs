namespace OhmKernel.Contracts;

/// Text a Settings page shows, which each platform resolves in the person's
/// language: Swift receives a localized `String` and the desktop interface an
/// English `string`. A case's shape says how: words from a fixed set's
/// `[Localized]` property, a count, words the person wrote, or a number
/// formatted in a style.
[ContractUnion(ResolvesToText = true)]
public abstract record SettingsText;

#region Words

/// Words the person wrote, shown as they are and never translated, such as a
/// Space's name.
public sealed record SettingsLiteralText(string Text) : SettingsText;

/// A page's title, `SettingsDestination.Title`.
[LocalizedSource(nameof(SettingsDestination.Title))]
public sealed record SettingsDestinationTitleText(SettingsDestination Destination) : SettingsText;

/// A group's heading, `SettingsSection.Title`.
public sealed record SettingsSectionTitleText(SettingsSection Section) : SettingsText;

/// A row's title, `SettingsItem.Title`.
[LocalizedSource(nameof(SettingsItem.Title))]
public sealed record SettingsItemTitleText(SettingsItem Item) : SettingsText;

/// The line under a row's title, `SettingsItem.Subtitle`, for an item that has
/// one.
[LocalizedSource(nameof(SettingsItem.Subtitle))]
public sealed record SettingsItemSubtitleText(SettingsItem Item) : SettingsText;

/// The note under a group, `SettingsFootnote.Text`.
public sealed record SettingsFootnoteText(SettingsFootnote Footnote) : SettingsText;

/// What a new window shows first, `StartupBehavior.Title`.
public sealed record SettingsStartupBehaviorText(StartupBehavior Behavior) : SettingsText;

/// Where a new tab goes, `NewTabPosition.Title`.
public sealed record SettingsNewTabPositionText(NewTabPosition Position) : SettingsText;

/// Where a closed pinned or saved tab opens, `SavedTabClosePolicy.Title`.
public sealed record SettingsClosePolicyText(SavedTabClosePolicy Policy) : SettingsText;

/// Where a link from another app opens, `ExternalLinkDestination.Title`.
public sealed record SettingsExternalLinkDestinationText(ExternalLinkDestination Destination) : SettingsText;

/// How long an idle Quick Window lives, `QuickWindowArchivePolicy.Title`.
public sealed record SettingsArchivePolicyText(QuickWindowArchivePolicy Policy) : SettingsText;

/// The key that opens a clicked link in Peek with its symbol, as a keyboard
/// with Command and Option names it, `LinkPeekModifier.Title`.
[LocalizedSource(nameof(LinkPeekModifier.Title))]
public sealed record SettingsPeekModifierText(LinkPeekModifier Modifier) : SettingsText;

/// The key that opens a clicked link in Peek as a keyboard with Ctrl and Alt
/// names it, `LinkPeekModifier.KeyTitle`.
[LocalizedSource(nameof(LinkPeekModifier.KeyTitle))]
public sealed record SettingsPeekModifierKeyText(LinkPeekModifier Modifier) : SettingsText;

/// Plain words from a `SpaceQuestionLabel`, such as a confirmation button.
public sealed record SettingsSpaceQuestionText(SpaceQuestionLabel Label) : SettingsText;

/// Words from a `SpaceQuestionLabel` naming one Space.
public sealed record SettingsSpaceQuestionNamedText(SpaceQuestionLabel Label, string Argument) : SettingsText;

/// Words from a `SpaceQuestionLabel` naming two Spaces.
public sealed record SettingsSpaceQuestionPairText(SpaceQuestionLabel Label, string First, string Second) : SettingsText;

/// Words from a `SpaceQuestionLabel` naming a Space and counting its Sub-Spaces.
public sealed record SettingsSpaceQuestionCountText(SpaceQuestionLabel Label, string Argument, int Count) : SettingsText;

/// Words from `SettingsLabel` with no arguments.
public sealed record SettingsLabelText(SettingsLabel Label) : SettingsText;

/// Words from `SettingsLabel` that spell `%lld` for `Count`.
public sealed record SettingsCountText(SettingsLabel Label, int Count) : SettingsText;

/// How the palette arranges its rows, `PaletteLayout.Title`.
public sealed record SettingsPaletteLayoutText(PaletteLayout Layout) : SettingsText;

/// When a space after a provider's shortcut searches it, `SearchProviderSpaceTrigger.Title`.
[LocalizedSource(nameof(SearchProviderSpaceTrigger.Title))]
public sealed record SettingsProviderSpaceTriggerText(SearchProviderSpaceTrigger Trigger) : SettingsText;

/// What a person types for that choice, `SearchProviderSpaceTrigger.Example`.
[LocalizedSource(nameof(SearchProviderSpaceTrigger.Example))]
public sealed record SettingsProviderSpaceTriggerExampleText(SearchProviderSpaceTrigger Trigger) : SettingsText;

/// How much Ohm blocks, `ContentBlockingLevel.Title`.
[LocalizedSource(nameof(ContentBlockingLevel.Title))]
public sealed record SettingsContentBlockingLevelText(ContentBlockingLevel Level) : SettingsText;

/// What a blocking level does, `ContentBlockingLevel.Summary`.
[LocalizedSource(nameof(ContentBlockingLevel.Summary))]
public sealed record SettingsContentBlockingLevelSummaryText(ContentBlockingLevel Level) : SettingsText;

/// What a background tab keeps doing, `BackgroundPageActivity.Title`.
public sealed record SettingsBackgroundPageActivityText(BackgroundPageActivity Activity) : SettingsText;

/// Words from `SettingsLabel` that spell two `%@` placeholders for `First` and `Second`.
public sealed record SettingsLabelPairText(SettingsLabel Label, string First, string Second) : SettingsText;

/// Light, dark or as the system is, `AppearanceMode.Title`.
public sealed record SettingsAppearanceModeText(AppearanceMode Mode) : SettingsText;

/// How thick the sidebar's material is, `SurfaceMaterial.Title`.
public sealed record SettingsSurfaceMaterialText(SurfaceMaterial Material) : SettingsText;

/// Whether the material reads light or dark, `SurfaceTone.Title`.
public sealed record SettingsSurfaceToneText(SurfaceTone Tone) : SettingsText;

/// A named corner radius, `CornerRadiusPreset.Title`.
public sealed record SettingsCornerRadiusPresetText(CornerRadiusPreset Preset) : SettingsText;

/// The room the sidebar keeps, `SidebarSpacing.Title`.
public sealed record SettingsSidebarSpacingText(SidebarSpacing Spacing) : SettingsText;

/// How many pins a row holds, `PinLayout.Title`, its count spelled in.
public sealed record SettingsPinLayoutText(PinLayout Layout) : SettingsText;

/// Which tabs and pins wear a border, `TabBorderScope.Title`.
public sealed record SettingsTabBorderScopeText(TabBorderScope Scope) : SettingsText;

/// What the selected tab lies on, `SelectedTabStyle.Title`.
public sealed record SettingsSelectedTabStyleText(SelectedTabStyle Style) : SettingsText;

/// How tabs show what their pages are doing, `TabStatusStyle.Title`.
public sealed record SettingsTabStatusStyleText(TabStatusStyle Style) : SettingsText;

/// How much of the address the address field shows, `AddressDisplay.Title`.
public sealed record SettingsAddressDisplayText(AddressDisplay Display) : SettingsText;

/// A tab of a Space's page, `SettingsSpaceTab.Title`.
[LocalizedSource(nameof(SettingsSpaceTab.Title))]
public sealed record SettingsSpaceTabTitleText(SettingsSpaceTab Tab) : SettingsText;

/// When a Space archives the tabs nobody uses, `CurrentTabCleanup.Title`.
public sealed record SettingsCurrentTabCleanupText(CurrentTabCleanup Cleanup) : SettingsText;

/// How long a Space keeps a kind of record, `DataRetention.Title`.
[LocalizedSource(nameof(DataRetention.Title))]
public sealed record SettingsDataRetentionText(DataRetention Retention) : SettingsText;

/// How long a Space keeps a kind of record inside a sentence, `DataRetention.Phrase`.
[LocalizedSource(nameof(DataRetention.Phrase))]
public sealed record SettingsDataRetentionPhraseText(DataRetention Retention) : SettingsText;

/// The records a retention's cleanup deletes, inside a sentence, `DataRetentionCategory.Records`.
public sealed record SettingsRetainedRecordsText(DataRetentionCategory Category) : SettingsText;

/// Words from `SettingsLabel` that spell one `%@` for the text `Argument` resolves to.
public sealed record SettingsLabelNamedText(SettingsLabel Label, SettingsText Argument) : SettingsText;

/// Words from `SettingsLabel` that spell two `%@` placeholders for the texts `First` and `Second` resolve to.
public sealed record SettingsLabelTextPairText(SettingsLabel Label, SettingsText First, SettingsText Second) : SettingsText;

/// How far back clearing reaches, `BrowsingDataRange.Title`.
public sealed record SettingsBrowsingDataRangeText(BrowsingDataRange Range) : SettingsText;

/// What clearing removes, `BrowsingDataCategory.Title`.
[LocalizedSource(nameof(BrowsingDataCategory.Title))]
public sealed record SettingsBrowsingDataCategoryText(BrowsingDataCategory Category) : SettingsText;

/// Several texts read as one list in the person's language, joined as `Style` joins them.
public sealed record SettingsJoinedText(TextJoinStyle Style, IReadOnlyList<SettingsText> Parts) : SettingsText;

#endregion

#region Values

/// A number or a fraction shown as a percentage, in `Style`.
public sealed record SettingsNumberText(double Value, NumberTextStyle Style) : SettingsText;

#endregion
