using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Ranks the palette for one edit and gives the field and each row their moves.
/// `Origin`: The window, Space and source this palette speaks for.
/// `Text`: The exact field text.
/// `Narrowing`: The filter the field has entered.
/// `AllowsCompletion`: Whether this edit can show a continuation.
/// `Pasteboard`: The opening pasteboard text, when the host can offer it.
/// `Remote`: Suggestions from the request address the previous answer supplied.
[RefreshedBy(typeof(WindowChanged), typeof(WindowClosed), typeof(WorkspaceChanged), typeof(WorkspaceClosed),
    typeof(SpacesChanged), typeof(TabsChanged), typeof(FoldersChanged), typeof(HistoryChanged), typeof(ArchiveChanged),
    typeof(SpaceLockChanged), typeof(SpaceSettingsChanged), typeof(AppPreferencesChanged),
    typeof(SearchCatalogChanged), typeof(EnginesChanged), typeof(PageOpened), typeof(PageChanged), typeof(PageRemoved),
    typeof(TransientPagePromoted))]
public sealed record PaletteMatches(PaletteOrigin Origin, string Text, PaletteNarrowing Narrowing, bool AllowsCompletion,
    string? Pasteboard, PaletteRemoteReply? Remote, CommandPageFacts? PageFacts = null) : Query<PaletteFrame> {
    #region Variables

    /// Only capture holds the app lock.
    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    /// Captures the window's inputs, then ranks and projects them outside the lock.
    internal override PaletteFrame Answer(OhmApp app) => Answer(app, aliases: null);

    /// Applies local text only to the destinations already offered by the catalog.
    internal PaletteFrame Answer(OhmApp app, PaletteTextAliases? aliases) {
        var device = app.Device;
        DevicePlatform platform = device.Platform;
        Palette palette;
        PaletteRankingInput inputs;
        lock (app.Gate) {
            var (window, workspace, space) = device.PaletteRankingSource(Origin, app.Pages);
            palette = device.CapturePalette(workspace, space.Id, Origin.TabId, app.Pages.OpensInternalPages, app.Clock.Now,
                searchesCommandTerms: true);
            var surface = Origin.Surface;
            var catalog = device.PaletteCatalog(app);
            var page = Origin.PageId is { } pageId ? app.Pages.Hosted(pageId) : null;
            var commands = window is not null && surface.OffersCommands
                && (surface.OffersRestingCommands || !string.IsNullOrWhiteSpace(Text))
                ? device.PaletteCommands(window, workspace, catalog, PageFacts, page) : [];
            var settings = surface.OffersSettings ? catalog.Pages : [];
            inputs = Narrowing.Apply(new PaletteRankingInput(Text, commands, settings, [], Provider: null, Scope: null,
                AllowsCompletion, platform.Palette.SupportsPasteAndGo ? Pasteboard : null), device.SearchCatalog);
        }
        if (aliases is not null) {
            var commandText = aliases.Commands.ToLookup(alias => alias.Command);
            var settingsText = aliases.Settings.ToLookup(alias => alias.Destination.Name);
            inputs = inputs with {
                Commands = [.. inputs.Commands.Select(command => commandText[command.Command].FirstOrDefault() is { } alias
                    ? command with { Title = alias.Title, SectionTitle = alias.SectionTitle, ExtraTerms = $"{command.Title} {command.SectionTitle}" }
                    : command)],
                SettingsPages = [.. inputs.SettingsPages.Select(page => settingsText[page.Name].FirstOrDefault() is { } alias
                    ? page with { Title = alias.Title, Terms = $"{alias.Terms} {page.Title} {page.Terms}" } : page)]
            };
        }
        return palette.Frame(Origin, platform, inputs, Remote);
    }

    #endregion
}
