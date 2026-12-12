import {
    type MenuActionRow,
    type MenuNoteRow,
    type MenuRow,
    type MenuRowVisitor,
    type MenuSectionHeaderRow,
    type MenuSeparatorRow,
    type MenuSubmenuRow,
    type MenuToggleRow,
    visitMenuRow,
} from "@ohm/contracts";

import { CoreChoiceLine } from "./CoreChoiceLine";
import type { CoreMenuPresenter, MenuChoiceScope } from "./CoreMenuPresenter";
import { InertLine } from "./InertLine";
import MenuActionRowView from "./MenuActionRowView.svelte";
import type { MenuLine } from "./MenuLine";
import MenuNoteRowView from "./MenuNoteRowView.svelte";
import MenuSectionHeaderRowView from "./MenuSectionHeaderRowView.svelte";
import MenuSeparatorRowView from "./MenuSeparatorRowView.svelte";
import MenuSubmenuRowView from "./MenuSubmenuRowView.svelte";
import MenuToggleRowView from "./MenuToggleRowView.svelte";
import { MenuView } from "./MenuView";
import { SubmenuLine } from "./SubmenuLine";

/**
 * Makes each row of a menu the core answered into the line the menu layer
 * shows, through the core's `MenuRowVisitor`: the one place each kind of row
 * meets the component that draws it, which takes the row in its exact type,
 * and the way choosing it behaves. A row the person can choose hands its
 * choice to the presenter that asked.
 */
export class CoreMenuLines implements MenuRowVisitor<MenuLine> {
    // #region Variables

    private readonly presenter: CoreMenuPresenter;

    /** The captured context the rows still need when they are chosen. */
    private readonly scope: MenuChoiceScope | undefined;

    // #endregion

    // #region Constructors

    public constructor(presenter: CoreMenuPresenter, scope?: MenuChoiceScope) {
        this.presenter = presenter;
        this.scope = scope;
    }

    // #endregion

    // #region Actions - Rows

    /** The lines that show `rows`, in order. */
    public of(rows: readonly MenuRow[]): MenuLine[] {
        return rows.map((row) => visitMenuRow(row, this));
    }

    public menuActionRow(row: MenuActionRow): MenuLine {
        const view = MenuView.row(MenuActionRowView, { row });
        return new CoreChoiceLine(view, row.title, row.isEnabled, false, this.presenter, row.choice, this.scope);
    }

    public menuToggleRow(row: MenuToggleRow): MenuLine {
        const view = MenuView.row(MenuToggleRowView, { row });
        return new CoreChoiceLine(view, row.title, row.isEnabled, true, this.presenter, row.choice, this.scope);
    }

    public menuSubmenuRow(row: MenuSubmenuRow): MenuLine {
        return new SubmenuLine(MenuView.row(MenuSubmenuRowView, { row }), row.title, row.isEnabled, this.of(row.items));
    }

    public menuNoteRow(row: MenuNoteRow): MenuLine {
        return new InertLine(MenuView.row(MenuNoteRowView, { row }), row.title);
    }

    public menuSectionHeaderRow(row: MenuSectionHeaderRow): MenuLine {
        return new InertLine(MenuView.row(MenuSectionHeaderRowView, { row }), row.title);
    }

    public menuSeparatorRow(row: MenuSeparatorRow): MenuLine {
        return new InertLine(MenuView.row(MenuSeparatorRowView, { row }), "");
    }

    // #endregion
}
