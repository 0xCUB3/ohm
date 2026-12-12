import { MenuSectionHeaderRow, MenuSeparatorRow } from "@ohm/contracts";
import { ShellPageMenuRowKind } from "@ohm/core-client";

import { EngineChoiceLine } from "./EngineChoiceLine";
import EngineMenuRowView from "./EngineMenuRowView.svelte";
import type { EnginePageMenu } from "./EnginePageMenu";
import type { EnginePageMenuRow } from "./EnginePageMenuRow";
import EngineSubmenuRowView from "./EngineSubmenuRowView.svelte";
import { InertLine } from "./InertLine";
import type { MenuLine } from "./MenuLine";
import MenuSectionHeaderRowView from "./MenuSectionHeaderRowView.svelte";
import MenuSeparatorRowView from "./MenuSeparatorRowView.svelte";
import { MenuView } from "./MenuView";
import { SubmenuLine } from "./SubmenuLine";

/**
 * How the window draws each kind of row a page's engine sends
 * (`ShellPageMenuRowKind`), and how choosing it behaves: a command, and a
 * check or radio choice with its checkmark, answer the engine; a submenu
 * opens its rows; a separator and a title can't be chosen. This is the one
 * place each kind meets the component that draws it.
 */
export class EngineMenuRowShape {
    // #region Static Variables

    public static readonly command = new EngineMenuRowShape(ShellPageMenuRowKind.command, (row, menu) =>
        EngineMenuRowShape.choice(row, menu, false, false),
    );

    public static readonly check = new EngineMenuRowShape(ShellPageMenuRowKind.check, (row, menu) =>
        EngineMenuRowShape.choice(row, menu, true, false),
    );

    public static readonly radio = new EngineMenuRowShape(ShellPageMenuRowKind.radio, (row, menu) =>
        EngineMenuRowShape.choice(row, menu, true, true),
    );

    public static readonly submenu = new EngineMenuRowShape(
        ShellPageMenuRowKind.submenu,
        (row, menu) =>
            new SubmenuLine(
                MenuView.row(EngineSubmenuRowView, { row }),
                row.title,
                row.isEnabled,
                menu.linesOf(row.row.submenu),
            ),
    );

    public static readonly separator = new EngineMenuRowShape(ShellPageMenuRowKind.separator, () =>
        EngineMenuRowShape.divider(),
    );

    public static readonly title = new EngineMenuRowShape(
        ShellPageMenuRowKind.title,
        (row) =>
            new InertLine(
                MenuView.row(MenuSectionHeaderRowView, { row: MenuSectionHeaderRow({ title: row.title }) }),
                row.title,
            ),
    );

    public static readonly all: readonly EngineMenuRowShape[] = [
        EngineMenuRowShape.command,
        EngineMenuRowShape.check,
        EngineMenuRowShape.radio,
        EngineMenuRowShape.submenu,
        EngineMenuRowShape.separator,
        EngineMenuRowShape.title,
    ];

    // #endregion

    // #region Variables

    /** The kind of row it draws. */
    private readonly kind: ShellPageMenuRowKind;

    private readonly make: (row: EnginePageMenuRow, menu: EnginePageMenu) => MenuLine;

    // #endregion

    // #region Constructors

    private constructor(kind: ShellPageMenuRowKind, make: (row: EnginePageMenuRow, menu: EnginePageMenu) => MenuLine) {
        this.kind = kind;
        this.make = make;
    }

    // #endregion

    // #region Actions - Lines

    /** How the window draws a row of `kind`; every kind the shell names has one. */
    public static of(kind: ShellPageMenuRowKind): EngineMenuRowShape {
        return EngineMenuRowShape.all.find((shape) => shape.kind === kind) ?? EngineMenuRowShape.command;
    }

    /** The line that shows `row` of `menu`. */
    public line(row: EnginePageMenuRow, menu: EnginePageMenu): MenuLine {
        return this.make(row, menu);
    }

    /** The line between two groups of a page's menu, Ohm's and its engine's. */
    public static divider(): MenuLine {
        return new InertLine(MenuView.row(MenuSeparatorRowView, { row: MenuSeparatorRow() }), "");
    }

    private static choice(
        row: EnginePageMenuRow,
        menu: EnginePageMenu,
        checkable: boolean,
        exclusive: boolean,
    ): MenuLine {
        return new EngineChoiceLine(
            MenuView.row(EngineMenuRowView, { row, checkable, exclusive }),
            row,
            checkable,
            menu,
        );
    }

    // #endregion
}
