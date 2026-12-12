namespace OhmKernel.Contracts;

/// Text the utility lists, their download rows and the downloads badge show,
/// which each platform resolves in the person's language: Swift receives a
/// localized `String` and the desktop interface an English `string`. A case's
/// shape says how: words from a fixed set's `[Localized]` property, a count,
/// arguments that are text themselves, or a value formatted in a style.
[ContractUnion(ResolvesToText = true)]
public abstract record UtilityText;

#region Words

/// Text shown as it is and never translated: a page title, a host, a filename,
/// a search, or a message a download carries.
public sealed record UtilityLiteralText(string Text) : UtilityText;

/// A label from `UtilityLabel` with no arguments.
public sealed record UtilityLabelText(UtilityLabel Label) : UtilityText;

/// A label from `UtilityLabel` that spells `%lld` for `Count`, in the
/// catalog's plural form for it.
public sealed record UtilityCountText(UtilityLabel Label, int Count) : UtilityText;

/// A label from `UtilityLabel` that spells `%@` for `Argument`.
public sealed record UtilityFormattedText(UtilityLabel Label, UtilityText Argument) : UtilityText;

/// A label from `UtilityLabel` that spells `%@` twice, for `First` and then
/// `Second`.
public sealed record UtilityPairText(UtilityLabel Label, UtilityText First, UtilityText Second) : UtilityText;

/// A label from `UtilityLabel` that spells `%@` for `Argument` and then `%lld`
/// for `Count`, in the catalog's plural form for it.
public sealed record UtilityNamedCountText(UtilityLabel Label, UtilityText Argument, int Count) : UtilityText;

/// A time section's fixed heading, `UtilityTimeSection.Title`.
[LocalizedSource(nameof(UtilityTimeSection.Title))]
public sealed record UtilityTimeSectionTitleText(UtilityTimeSection Section) : UtilityText;

/// A time section's heading for `Count` days or weeks, from
/// `UtilityTimeSection.TitleFormat`.
[LocalizedSource(nameof(UtilityTimeSection.TitleFormat))]
public sealed record UtilityTimeSectionCountText(UtilityTimeSection Section, int Count) : UtilityText;

/// What an empty surface is called, `UtilitySurface.EmptyTitle`.
[LocalizedSource(nameof(UtilitySurface.EmptyTitle))]
public sealed record UtilitySurfaceEmptyTitleText(UtilitySurface Surface) : UtilityText;

/// What an empty surface says it lists, `UtilitySurface.EmptyDescription`.
[LocalizedSource(nameof(UtilitySurface.EmptyDescription))]
public sealed record UtilitySurfaceEmptyDescriptionText(UtilitySurface Surface) : UtilityText;

/// That nothing on a surface matches `Query`, from
/// `UtilitySurface.NoResultsFormat`.
[LocalizedSource(nameof(UtilitySurface.NoResultsFormat))]
public sealed record UtilitySurfaceNoResultsText(UtilitySurface Surface, UtilityText Query) : UtilityText;

/// Why a tab was archived, `ArchiveReason.Title`.
public sealed record UtilityArchiveReasonText(ArchiveReason Reason) : UtilityText;

/// Where a finished download goes, `DownloadDestination.Title`.
public sealed record UtilityDownloadDestinationText(DownloadDestination Destination) : UtilityText;

/// Where a download stands, `DownloadPhase.Title`, for a phase that has one.
public sealed record UtilityDownloadPhaseText(DownloadPhase Phase) : UtilityText;

/// Why a download stopped, `DownloadFailure.Message`.
public sealed record UtilityDownloadFailureText(DownloadFailure Failure) : UtilityText;

#endregion

#region Values

/// A calendar date in `Style`, in the person's calendar and time zone.
public sealed record UtilityDateText(DateTimeOffset Date, DateTextStyle Style) : UtilityText;

/// A number of bytes in the units of `Style`.
public sealed record UtilityByteSizeText(long Bytes, ByteSizeStyle Style) : UtilityText;

/// A length of time in `Style`.
public sealed record UtilityDurationText(TimeSpan Duration, DurationTextStyle Style) : UtilityText;

/// A number or a fraction shown as a percentage, in `Style`.
public sealed record UtilityNumberText(double Value, NumberTextStyle Style) : UtilityText;

/// `Parts` joined in `Style`, leaving out a part that resolves to nothing.
public sealed record UtilityJoinedText(TextJoinStyle Style, IReadOnlyList<UtilityText> Parts) : UtilityText;

#endregion
