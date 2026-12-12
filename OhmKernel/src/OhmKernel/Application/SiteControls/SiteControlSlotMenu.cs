using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The edit operations for one top action's context menu, as in SiteControlsTileMenu.
public sealed record SiteControlSlotMenu(SiteControlTarget Target, int Slot, SiteControlAction Expected) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        var menu = new MenuBuilder();
        var top = app.Device.SiteControlTopActions.Actions;
        if (Target.Current(app) is not { SiteControlShowsError: false } page || top.ElementAtOrDefault(Slot) != Expected)
            return menu.Build();
        var replacements = new MenuBuilder();
        var offered = SiteControlAction.All.Where(action => action.IsOffered(app.Device.Platform, page.Engine.Supports));
        foreach (var group in offered.GroupBy(action => action.Group)) {
            replacements.Separator().Add(new MenuSectionHeaderRow(new MenuLiteralTitle(group.Key.Title)));
            foreach (var action in group)
                replacements.Add(new MenuActionRow(new MenuLiteralTitle(action.Title), new SymbolMenuIcon(action.Symbol),
                    new SiteControlSlotChoice(Target, Slot, Expected, SiteControlSlotEdit.Replace, action)));
        }
        var replace = SiteControlSlotEdit.Replace;
        if (!replacements.IsEmpty)
            menu.Add(new MenuSubmenuRow(new MenuLiteralTitle(replace.Label.Text), new SymbolMenuIcon(replace.Symbol),
                replacements.Build().Rows));
        menu.Add(Row(SiteControlSlotEdit.MoveLeft, Slot > 0));
        menu.Add(Row(SiteControlSlotEdit.MoveRight, Slot + 1 < top.Count));
        menu.Add(Row(SiteControlSlotEdit.Remove, top.Count > 1));
        menu.Separator().Add(Row(SiteControlSlotEdit.Edit)).Add(Row(SiteControlSlotEdit.Reset));
        return menu.Build();
    }

    private MenuActionRow Row(SiteControlSlotEdit edit, bool isEnabled = true) =>
        new(new MenuLiteralTitle(edit.Label.Text), new SymbolMenuIcon(edit.Symbol),
            new SiteControlSlotChoice(Target, Slot, Expected, edit), IsEnabled: isEnabled);

    #endregion
}
