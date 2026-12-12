using OhmKernel.Contracts;

namespace OhmKernel.Domain;

/// The captured inputs to palette ranking, after applying its surface and narrowing.
internal sealed record PaletteRankingInput(string Text, IReadOnlyList<PaletteCommand> Commands,
    IReadOnlyList<PaletteSettingsPage> SettingsPages, IReadOnlyList<string> Remote, SearchProvider? Provider,
    PaletteScope? Scope, bool AllowsCompletion, string? Pasteboard);

/// Command text authorized by the core's catalog and the window's availability.
internal sealed record PaletteCommand(ShortcutCommand Command, string Title, string SectionTitle, string? ExtraTerms = null);

/// Settings text authorized by the core's catalog.
internal sealed record PaletteSettingsPage(string Name, string Title, string Terms);
