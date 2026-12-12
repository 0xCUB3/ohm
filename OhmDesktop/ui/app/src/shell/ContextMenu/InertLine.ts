import { MenuLine } from "./MenuLine";
import type { MenuView } from "./MenuView";

/** A row the person cannot choose: a note such as how many tabs are selected, a section's header, or a separator. */
export class InertLine extends MenuLine {
    // #region Constructors

    public constructor(view: MenuView, title: string) {
        super(view, title, false, false);
    }

    // #endregion

    // #region Actions - Choosing

    public perform(): void {}

    // #endregion
}
