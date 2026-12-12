using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

#region Types

/// The command and Settings catalogs that the offered engine capabilities allow.
internal sealed record PaletteCatalog(
    /// The capabilities the catalogs were built from.
    IReadOnlyList<EngineCapability> Offered,
    /// The commands available on this device.
    IReadOnlyList<PaletteCommand> Commands,
    /// The Settings pages available on this device.
    IReadOnlyList<PaletteSettingsPage> Pages);

#endregion

internal sealed partial class Device {
    #region Variables

    /// The most recently captured catalogs, read under the app lock.
    private PaletteCatalog? paletteCatalog;

    #endregion

    #region Actions - Palette catalog

    /// Returns the catalogs, rebuilding them when the engine capabilities change.
    internal PaletteCatalog PaletteCatalog(OhmApp app) {
        var engines = app.RegisteredEngines();
        if (paletteCatalog is { } catalog && catalog.Offered.SequenceEqual(engines.Offered)) return catalog;
        var commands = Engines.OfferedCommands(engines, Platform).Where(command => command.OffersInPalette);
        var settings = new SettingsCatalog().Answer(app).Offered
            .Where(destination => Platform.Palette.OffersExpandedAppearanceSettings || destination != SettingsDestination.MoreCustomization);
        return paletteCatalog = new(engines.Offered,
            [.. commands.Select(command => new PaletteCommand(command, command.Title, command.Section.Title))],
            [.. settings.Select(destination =>
                new PaletteSettingsPage(destination.Name, destination.Title, $"{destination.Subtitle} {destination.SearchTerms}"))]);
    }

    /// Applies the command catalog's window availability rules to the current question.
    internal IReadOnlyList<PaletteCommand> PaletteCommands(Window window, NativeSessionAuthority workspace, PaletteCatalog catalog,
        CommandPageFacts? pageFacts, Page? page) {
        var session = workspace.Current;
        WindowCommandFacts facts;
        lock (gate) facts = window.CommandFacts(session, workspace.IsPrivateBrowsing);
        var commands = new List<PaletteCommand>();
        foreach (var entry in catalog.Commands) {
            if (entry.Command.WaitsInPaletteUntilAvailable && !entry.Command.IsAvailable(facts)) continue;
            var toggle = entry.Command.PageToggle(Platform, pageFacts, page);
            if (toggle?.CanRun == false) continue;
            commands.Add(toggle is null ? entry : entry with { Title = toggle.ActionTitle });
        }
        return commands;
    }

    #endregion
}
