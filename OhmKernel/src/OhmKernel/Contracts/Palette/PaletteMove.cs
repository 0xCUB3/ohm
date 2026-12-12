namespace OhmKernel.Contracts;

#region Types

/// The operation a row or field offer asks the host to perform.
[ContractUnion(HasPerformer = true)]
public abstract record PaletteMove;

/// Sends a core-owned pick and closes the palette on acceptance.
/// `Commit`: The concrete pick to send.
public sealed record PaletteCommitMove(CommitPalettePick Commit) : PaletteMove;

/// Slides to a Space and commits at the pager handoff.
/// `SpaceId`: The destination Space.
/// `Commit`: The pick to commit at the handoff.
public sealed record PaletteSpaceMove(Guid SpaceId, CommitPalettePick Commit) : PaletteMove;

/// Runs a command through the window’s existing command path.
/// `Command`: The catalog command to run.
/// `Remember`: The memory to send after acceptance.
public sealed record PaletteCommandMove(ShortcutCommand Command, RememberPalettePick? Remember) : PaletteMove;

/// Opens a page in the host’s Settings presenter.
/// `Destination`: The Settings page to show.
/// `Remember`: The memory to send after opening.
public sealed record PaletteSettingsMove(SettingsDestination Destination, RememberPalettePick? Remember) : PaletteMove;

/// Copies a literal calculator answer.
/// `Text`: The answer to copy.
public sealed record PaletteCopyMove(string Text) : PaletteMove;

/// Opens an address through a native destination.
/// `Origin`: The source of the navigation.
/// `Address`: The address to open.
/// `Opening`: The native opening to use.
/// `Remember`: The memory to send after opening.
/// `HttpFallback`: The validated fallback for this opening, when one was offered.
public sealed record PaletteNativeOpenMove(PaletteOrigin Origin, string Address,
    PaletteOpening Opening, RememberPalettePick? Remember, string? HttpFallback) : PaletteMove;

/// Narrows the field to a search provider.
/// `Provider`: The provider to enter.
/// `Text`: The text to leave in the field.
/// `TabHint`: The hint for entering this provider.
/// `Field`: The words shown immediately when the field enters this provider.
public sealed record PaletteProviderMove(SearchProvider Provider, string Text, string TabHint, PaletteFieldText Field) : PaletteMove;

/// Narrows the field to one scope.
/// `Scope`: The scope to enter.
/// `Text`: The text to leave in the field.
/// `AccessibleTitle`: The accessible name of the scope offer.
/// `Field`: The words shown immediately when the field enters this scope.
public sealed record PaletteScopeMove(PaletteScope Scope, string Text, string AccessibleTitle, PaletteFieldText Field) : PaletteMove;

/// Accepts the continuation the field shows.
public sealed record PaletteAcceptMove() : PaletteMove;

/// Moves to the next result while keeping focus in the field.
public sealed record PaletteNextMove() : PaletteMove;

#endregion
