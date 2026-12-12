namespace OhmKernel.Contracts;

#region Types

/// The ranked rows and offers for one edit.
/// `Groups`: The ordered result groups.
/// `Continuation`: The inline completion, if offered.
/// `Tab`: The moves Tab can take.
/// `ProviderChips`: The provider chips offered above the results.
/// `Entry`: The narrowing named in the typed text, if any.
/// `SuggestionAddress`: The address the host may ask for suggestions.
/// `Field`: The text for the current field and narrowing.
public sealed record PaletteFrame(IReadOnlyList<PaletteRankedGroup> Groups, AddressContinuation? Continuation, PaletteTabChoices Tab,
    IReadOnlyList<PaletteProviderChip> ProviderChips, PaletteMove? Entry, string? SuggestionAddress, PaletteFieldText Field);

/// A search provider the typed text matches, offered as a chip above the results.
/// `Provider`: The provider whose shortcut and icon the chip displays.
/// `Title`: The action's tooltip and accessible name.
/// `Enter`: The move pressing the chip performs.
public sealed record PaletteProviderChip(SearchProvider Provider, string Title, PaletteProviderMove Enter);

/// One group in the order it ranked.
/// `Section`: The section the rows belong to.
/// `Rows`: The ordered rows in the section.
public sealed record PaletteRankedGroup(PaletteSection Section, IReadOnlyList<PaletteRankedRow> Rows);

/// A displayed row and the moves it offers.
/// `Id`: The identity of the result across answers.
/// `Row`: The ranker’s presentation for the result.
/// `Primary`: The default move.
/// `Alternates`: The moves offered for other modifier masks.
/// `Forget`: The action to forget this result when allowed.
/// `IsProminent`: Whether the row is a primary action or top hit.
/// `ShowsCategory`: Whether to show the kind alongside the result.
public sealed record PaletteRankedRow(string Id, PaletteRow Row, PaletteKeyChoice Primary,
    IReadOnlyList<PaletteKeyChoice> Alternates, ForgetPalettePick? Forget, bool IsProminent, bool ShowsCategory);

/// A move and its opening hint for one exact key mask.
/// `Modifiers`: The exact modifiers for this choice.
/// `Opening`: The opening and its hint.
/// `Move`: The operation this choice performs.
public sealed record PaletteKeyChoice(ShortcutModifiers Modifiers, PaletteOpening Opening, PaletteMove Move);

/// The moves available from Tab at the current edit.
/// `WithCompletion`: The move at the end of the field with a visible completion.
/// `WithoutCompletion`: The move at the end of the field without a visible completion.
/// `AwayFromEnd`: The move when the field cannot accept an offer.
public sealed record PaletteTabChoices(PaletteMove WithCompletion, PaletteMove WithoutCompletion, PaletteMove AwayFromEnd);

/// What the field may continue matching during a local edit.
/// `Completion`: The existing proposal and its accepted spelling.
/// `FoldedThrough`: The UTF-16 offset where exact matching begins.
public sealed record AddressContinuation(AddressCompletion Completion, int FoldedThrough);

/// The words the field uses for its current narrowing.
/// `Placeholder`: The placeholder shown when the field is empty.
/// `LeaveSearchTitle`: The tooltip of the leave-search button, when present.
/// `LeaveSearchLabel`: The accessible name of the leave-search button, when present.
public sealed record PaletteFieldText(string Placeholder, string? LeaveSearchTitle, string? LeaveSearchLabel);

/// The window and source that own a palette.
/// `WindowId`: The window that owns the palette.
/// `SpaceId`: The Space the palette spoke for when it ranked.
/// `TabId`: The source tab, when the surface has one.
/// `PageId`: The hosted source page, when there is one.
/// `Surface`: The surface that presents the palette.
public sealed record PaletteOrigin(Guid WindowId, Guid SpaceId, Guid? TabId, Guid? PageId, PaletteSurface Surface);

/// A palette's source changed since the answer was prepared.
/// `WindowId`: The window that owned the answer.
public sealed record PaletteSourceChanged(Guid WindowId) : Rejection;

/// The source cannot use this opening.
/// `Opening`: The opening the pick asked for.
public sealed record PaletteOpeningUnavailable(PaletteOpening Opening) : Rejection;

/// Localized text for catalog entries. It cannot add destinations or change availability.
public sealed record PaletteTextAliases(IReadOnlyList<PaletteCommandAlias> Commands, IReadOnlyList<PaletteSettingsAlias> Settings);

/// The localized title and section of a catalog command.
public sealed record PaletteCommandAlias(ShortcutCommand Command, string Title, string SectionTitle);

/// The localized title and searchable text of a catalog Settings destination.
public sealed record PaletteSettingsAlias(SettingsDestination Destination, string Title, string Terms);

#endregion
