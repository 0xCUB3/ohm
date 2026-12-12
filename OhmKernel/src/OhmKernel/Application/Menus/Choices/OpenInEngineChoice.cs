using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another registered engine chosen from the Page menu to move the page
/// `PageId` to, as the Mac's Open Page in rows move it.
public sealed record OpenInEngineChoice(Guid PageId, EngineKind Engine) : MenuChoice {
    #region Actions - Menus

    /// A row for each registered engine the page `subject`'s window shows is
    /// not on, titled "Open Page in" the engine.
    internal static IEnumerable<MenuRow> Rows(MenuBarSubject subject) {
        if (subject.Commands.ShownPage is not { } page) yield break;
        foreach (var engine in EngineKind.All) {
            if (engine == page.Engine.Kind || subject.App.Engines.Registered(engine) is null) continue;
            yield return new MenuActionRow(MenuLabel.OpenPageIn.WithTitle(new MenuEngineTitle(engine)),
                new SymbolMenuIcon("arrow.triangle.swap"), new OpenInEngineChoice(page.Id, engine));
        }
    }

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (turn.App.Pages.Hosted(PageId) is { } page && page.Engine.Kind != Engine
            && turn.App.Engines.Registered(Engine) is not null) {
            turn.Commit(new RehostPage(PageId, Engine));
        }
    }

    #endregion
}
