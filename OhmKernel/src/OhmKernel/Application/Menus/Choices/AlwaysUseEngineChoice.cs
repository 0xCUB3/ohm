using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The engine the site of the page `PageId` always opens on. `Always` moves
/// the page there and remembers it; otherwise the choice is undone and the
/// page goes back to the engine the site opens on without it.
public sealed record AlwaysUseEngineChoice(Guid PageId, EngineKind Engine, bool Always) : MenuChoice {
    #region Actions - Menus

    /// A row for each registered engine `page`'s site would not open on by
    /// itself, checked while the person chose it. A page without a web address
    /// has none.
    internal static IEnumerable<MenuRow> Rows(OhmApp app, Page page) {
        if (page.Live.Address is not { } address || new WebAddress(address).Origin is not { IsValid: true } site) yield break;
        var usual = app.Pages.Usual(page.SpaceId, site)?.Kind;
        var chosen = app.Device.ChosenEngine(page.SpaceId, site);
        var label = app.Device.KeepsEngineChoices(page.SpaceId) ? MenuLabel.AlwaysUseEngine : MenuLabel.UseEngineThisSession;
        foreach (var engine in EngineKind.All.Where(engine => engine != usual && app.Engines.Registered(engine) is not null))
            yield return new MenuToggleRow(label.WithPair(new MenuEngineTitle(engine), site.ShortName),
                new SymbolMenuIcon("globe"), new AlwaysUseEngineChoice(page.Id, engine, Always: engine != chosen), IsChecked: engine == chosen);
    }

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (turn.App.Pages.Hosted(PageId) is null || turn.App.Engines.Registered(Engine) is null) return;
        turn.Commit(Always ? new RehostPage(PageId, Engine, RemembersSite: true) : new ForgetPageEngine(PageId));
    }

    #endregion
}
