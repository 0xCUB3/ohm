using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Ohm's rows in the context menu of the page `PageId` that the window
/// `WindowId` shows, opened on the link `LinkUrl` and the selection
/// `SelectionText` its engine reported, as the Mac's `BrowserPageContextMenu`
/// places them around the engine's own rows. Ahead of them: Open Link in
/// Peek, Open Link in Split View, the other Spaces under Open Link in, and
/// Search with the Space's engine, or, on a page without a tab, Open Link in
/// New Quick Window. After them: spelling in an editable field the engine
/// identifies with `CanCheckSpelling`, then Block Element. The engine's row that opens
/// the link in a new tab leads the menu wherever the engine put it, on a page
/// with a tab. A page the core doesn't host gets no rows.
public sealed record PageContentMenu(Guid? WindowId, Guid PageId, string? LinkUrl, string? SelectionText, bool IsMainFrame,
    bool CanCheckSpelling = false)
    : Query<PageContentMenuAnswer> {
    #region Actions - Answering

    internal override PageContentMenuAnswer Answer(OhmApp app) {
        if (PageContentMenuSubject.Of(app, WindowId, PageId, LinkUrl, SelectionText) is not { } subject) return new([], [], false);
        var leading = new MenuBuilder()
            .Add(PageContentMenuAction.Peek.Row(subject))
            .Add(PageContentMenuAction.SplitView.Row(subject))
            .Submenu(MenuLabel.OpenLinkIn, "square.stack.3d.up", spaces => PageLinkToSpaceChoice.AddRows(spaces, subject))
            .Add(PageContentMenuAction.SearchSelection.Row(subject))
            .Add(PageContentMenuAction.QuickWindow.Row(subject))
            .Build();
        var trailing = new MenuBuilder();
        if (CanCheckSpelling) {
            trailing.Submenu(MenuLabel.Spelling, "textformat.abc",
                spelling => spelling.Add(PageContentMenuAction.CheckSpelling.Row(subject)));
            trailing.Separator();
        }
        if (IsMainFrame || !subject.Platform.Pages.RequiresMainFrameForElementPicker)
            trailing.Add(PageContentMenuAction.BlockElement.Row(subject));
        return new(leading.Rows, trailing.Build().Rows, subject.HasTab);
    }

    #endregion
}
