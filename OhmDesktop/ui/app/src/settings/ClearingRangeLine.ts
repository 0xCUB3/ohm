import type { BrowsingDataRange } from "@ohm/contracts";

import { MenuLine } from "../shell/ContextMenu/MenuLine";
import { MenuView } from "../shell/ContextMenu/MenuView";
import type { BrowsingDataClearing } from "./BrowsingDataClearing.svelte";
import ClearingRangeRowView from "./ClearingRangeRowView.svelte";

/**
 * One time range of Clear browsing data's menu as the window's menu layer
 * shows it, as the Mac's picker lists them: its title, which is the core's,
 * checked where it is the range chosen. Choosing it chooses that range.
 */
export class ClearingRangeLine extends MenuLine {
    // #region Variables

    private readonly clearing: BrowsingDataClearing;
    private readonly range: BrowsingDataRange;

    // #endregion

    // #region Constructors

    public constructor(clearing: BrowsingDataClearing, range: BrowsingDataRange) {
        super(
            MenuView.row(ClearingRangeRowView, { title: range.title, checked: clearing.range === range }),
            range.title,
            true,
            true,
        );
        this.clearing = clearing;
        this.range = range;
    }

    // #endregion

    // #region Actions - Choosing

    public perform(): void {
        this.clearing.chooseRange(this.range);
    }

    // #endregion
}
