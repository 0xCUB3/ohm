using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Builds a menu's rows already normalized, as a platform presents them: a
/// separator only between two rows, never first, last or twice in a row, and
/// no submenu without rows.
internal sealed class MenuBuilder {
    #region Variables

    private readonly List<MenuRow> rows = [];
    private bool separates;

    /// Whether no row was added yet.
    internal bool IsEmpty => rows.Count == 0;

    #endregion

    #region Actions - Building

    /// Adds `row`, after a separator when one was asked for since the last
    /// row. A row a menu does not offer comes as null and adds nothing.
    internal MenuBuilder Add(MenuRow? row) {
        if (row is null) return this;
        if (separates) rows.Add(new MenuSeparatorRow());
        separates = false;
        rows.Add(row);
        return this;
    }

    /// Adds each of `added` in order.
    internal MenuBuilder Add(IEnumerable<MenuRow?> added) {
        foreach (var row in added) Add(row);
        return this;
    }

    /// Asks for a separator before the next row. Nothing separates the first
    /// row from the top of the menu, or the last from its end.
    internal MenuBuilder Separator() {
        separates = rows.Count > 0;
        return this;
    }

    /// Adds a submenu titled by `label` beside `symbol`, holding what
    /// `populate` adds, when it adds anything.
    internal MenuBuilder Submenu(MenuLabel label, string symbol, Action<MenuBuilder> populate) =>
        Submenu(label.Plain(), new SymbolMenuIcon(symbol), populate);

    /// Adds a submenu titled `title` beside `icon`, holding what `populate`
    /// adds, when it adds anything.
    internal MenuBuilder Submenu(MenuTitle title, MenuIcon icon, Action<MenuBuilder> populate) {
        var items = new MenuBuilder();
        populate(items);
        return items.IsEmpty ? this : Add(new MenuSubmenuRow(title, icon, [.. items.rows]));
    }

    /// The menu the rows make.
    internal MenuAnswer Build() => new([.. rows]);

    #endregion
}
