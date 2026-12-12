import type { EnginePageMenu } from "./EnginePageMenu";
import type { EnginePageMenuRow } from "./EnginePageMenuRow";
import { MenuLine } from "./MenuLine";
import type { MenuView } from "./MenuView";

/** A row of a page's engine the person can choose, which the page's menu answers the engine with. */
export class EngineChoiceLine extends MenuLine {
    // #region Variables

    private readonly menu: EnginePageMenu;
    private readonly row: EnginePageMenuRow;

    // #endregion

    // #region Constructors

    public constructor(view: MenuView, row: EnginePageMenuRow, showsCheck: boolean, menu: EnginePageMenu) {
        super(view, row.title, row.isEnabled, showsCheck);
        this.menu = menu;
        this.row = row;
    }

    // #endregion

    // #region Actions - Choosing

    public perform(): void {
        this.menu.choose(this.row);
    }

    // #endregion
}
