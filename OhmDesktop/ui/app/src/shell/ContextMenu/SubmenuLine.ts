import { MenuLine } from "./MenuLine";
import type { MenuPanel } from "./MenuPanel.svelte";
import type { MenuView } from "./MenuView";

/** A row that opens a panel of its own beside it, such as Move to Space. */
export class SubmenuLine extends MenuLine {
    // #region Variables

    /** The rows of the panel it opens. */
    private readonly lines: readonly MenuLine[];

    // #endregion

    // #region Constructors

    public constructor(view: MenuView, title: string, isEnabled: boolean, lines: readonly MenuLine[]) {
        super(view, title, isEnabled, false);
        this.lines = lines;
    }

    // #endregion

    // #region Actions - Choosing

    /** Opens its panel with its first row highlighted, as a click or Enter does. */
    public override choose(panel: MenuPanel, index: number): void {
        panel.openSubmenu(index, this.lines, true);
    }

    /** Opens its panel once the pointer rests, highlighting nothing in it. */
    public override rest(panel: MenuPanel, index: number): void {
        panel.openSubmenu(index, this.lines, false);
    }

    public override enter(panel: MenuPanel, index: number): void {
        if (this.isChoosable) panel.openSubmenu(index, this.lines, true);
    }

    /** A submenu's row does nothing of its own once the menu has gone. */
    public perform(): void {}

    // #endregion
}
