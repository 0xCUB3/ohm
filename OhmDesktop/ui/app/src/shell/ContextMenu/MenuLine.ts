import type { MenuPanel } from "./MenuPanel.svelte";
import type { MenuView } from "./MenuView";

/**
 * One row of an open menu as the window's menu layer handles it: the view
 * that draws it, the title typing finds it by, whether the person can choose
 * it, and what choosing it, resting on it and pressing the right arrow on it
 * do. A row the person chose does its work once the menu has gone, as a
 * menu's item does on Windows.
 */
export abstract class MenuLine {
    // #region Variables

    /** What draws the row. */
    public readonly view: MenuView;

    /** The title a typed letter finds the row by. */
    public readonly title: string;

    /** Whether the row can be highlighted and chosen. */
    public readonly isChoosable: boolean;

    /** Whether the row shows whether it is on, which gives its panel a column for the checkmark. */
    public readonly showsCheck: boolean;

    // #endregion

    // #region Constructors

    protected constructor(view: MenuView, title: string, isChoosable: boolean, showsCheck: boolean) {
        this.view = view;
        this.title = title;
        this.isChoosable = isChoosable;
        this.showsCheck = showsCheck;
    }

    // #endregion

    // #region Abstract Methods

    /** Does what choosing the row asks, once its menu has gone. */
    public abstract perform(): void;

    // #endregion

    // #region Actions - Choosing

    /** The person chose the row at `index` of `panel`: the menu goes, and the row does its work. */
    public choose(panel: MenuPanel, _index: number): void {
        panel.finish(this);
    }

    /** The pointer rested on the row: a submenu opened from another row of its panel closes. */
    public rest(panel: MenuPanel, _index: number): void {
        panel.closeDeeper();
    }

    /** The right arrow pressed while the row is highlighted, which only a submenu's row answers. */
    public enter(_panel: MenuPanel, _index: number): void {}

    /** Whether a typed `letter` finds the row. */
    public startsWith(letter: string): boolean {
        return this.isChoosable && this.title.toLocaleLowerCase().startsWith(letter);
    }

    // #endregion
}
