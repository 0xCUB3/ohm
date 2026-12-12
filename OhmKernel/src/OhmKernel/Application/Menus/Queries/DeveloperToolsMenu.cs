using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The overflow menu of BrowserDeveloperToolbar, bound to the page that shows it.
public sealed record DeveloperToolsMenu(CommandContext Context, bool OffersImageClipboard) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        var platform = app.Device.Platform;
        var run = CommandExecution.Create(app, Context, new ChangeFeed());
        if (!platform.SupportsDeveloperToolbar || run.CommandPage is not { } page) return new([]);

        var menu = new MenuBuilder().Add(MenuCommandChoice.Row(app, Context, ShortcutCommand.CopyPageLink,
            new MenuLiteralTitle(SiteControlAction.CopyLink.Title)));
        menu.Add(DeveloperCaptureMenu.Submenu(run, OffersImageClipboard));
        if (OffersImageClipboard) menu.Add(MenuCommandChoice.Row(app, Context, ShortcutCommand.CapturePage,
            new MenuLiteralTitle(SiteControlAction.CapturePage.ShortTitle)));

        menu.Separator().Add(InspectorControls(platform).Select(control => control.Action)
            .Where(action => action.IsOffered(platform, page.Supports))
            .Select(action => new MenuActionRow(new MenuLiteralTitle(action.Title),
                new SymbolMenuIcon(action.Symbol), new DeveloperInspectorChoice(action), run.Allows(action))));
        return menu.Build();
    }

    /// The page inspector controls, in BrowserDeveloperInspectorControls order.
    internal static IReadOnlyList<DeveloperInspectorControl> InspectorControls(DevicePlatform platform) =>
        [.. new[] { SiteControlAction.ToggleConsole, SiteControlAction.ToggleNetworkPanel, SiteControlAction.InspectElement }
            .Where(action => action.IsOffered(platform) && action.InspectorPanelToOpen.HasValue)
            .Select(action => new DeveloperInspectorControl(action, action.InspectorPanelToOpen.GetValueOrDefault()))];

    #endregion
}
