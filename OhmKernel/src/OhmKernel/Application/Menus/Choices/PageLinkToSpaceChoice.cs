using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another Space chosen from a page's context menu's Open Link in, to open
/// the link `LinkUrl` on the page `PageId` in a Quick Window of that Space's,
/// which Keep moves into it as a tab.
public sealed record PageLinkToSpaceChoice(Guid PageId, string LinkUrl, Guid SpaceId) : MenuChoice {
    #region Actions - Menus

    /// The rows of Open Link in: each other Space the link opens in, named and
    /// drawn as the Space, with a separator between Spaces that browse with
    /// different profiles.
    internal static void AddRows(MenuBuilder spaces, PageContentMenuSubject subject) {
        foreach (var run in subject.OtherSpaces) {
            spaces.Separator();
            foreach (var space in run)
                spaces.Add(new MenuActionRow(new MenuLiteralTitle(space.Settings.Name), space.MenuIcon,
                    new PageLinkToSpaceChoice(subject.Page.Id, subject.Link!, space.Id)));
        }
    }

    #endregion

    #region Actions - Choosing

    /// Asks the window to open the link in a Quick Window of the Space, while
    /// the page still offers it.
    internal override void Perform(MenuTurn turn) {
        if (PageContentMenuSubject.Of(turn.App, turn.WindowId, PageId, LinkUrl, selectionText: null) is { } subject
            && subject.OtherSpaces.Any(run => run.Any(space => space.Id == SpaceId))) {
            turn.Request(new OpenQuickWindow(SpaceId, subject.Link));
        }
    }

    #endregion
}
