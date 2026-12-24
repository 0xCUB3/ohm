using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another registered engine to reload the page `PageId` in, this page alone:
/// its site's other pages keep opening where they did.
public sealed record ReloadInEngineChoice(Guid PageId, EngineKind Engine) : MenuChoice {
    #region Actions - Menus

    /// "Reload in" each registered engine `page` is not on.
    internal static IEnumerable<MenuRow> Rows(OhmApp app, Page page) => EngineKind.All
        .Where(engine => engine != page.Engine.Kind && app.Engines.Registered(engine) is not null)
        .Select(engine => new MenuActionRow(MenuLabel.ReloadIn.WithTitle(new MenuEngineTitle(engine)),
            new SymbolMenuIcon("arrow.triangle.2.circlepath"), new ReloadInEngineChoice(page.Id, engine)));

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (turn.App.Pages.Hosted(PageId) is not null && turn.App.Engines.Registered(Engine) is not null)
            turn.Commit(new RehostPage(PageId, Engine));
    }

    #endregion
}
