import type { SettingsOption } from "@ohm/contracts";

import { MenuLine } from "../shell/ContextMenu/MenuLine";
import { MenuView } from "../shell/ContextMenu/MenuView";
import type { SettingsMenuChoice } from "./SettingsMenuChoice.svelte";
import SettingsOptionRowView from "./SettingsOptionRowView.svelte";

/**
 * One option of a Settings row's menu as the window's menu layer shows it,
 * as the Mac's pop-up button lists its options: checked where it is the one
 * chosen, with its icon where the core gives one. Choosing it commits what
 * the core says choosing it commits.
 */
export class SettingsOptionLine extends MenuLine {
    // #region Variables

    private readonly choice: SettingsMenuChoice;
    private readonly option: SettingsOption;

    // #endregion

    // #region Constructors

    public constructor(choice: SettingsMenuChoice, option: SettingsOption) {
        super(MenuView.row(SettingsOptionRowView, { option }), option.title, true, true);
        this.choice = choice;
        this.option = option;
    }

    // #endregion

    // #region Actions - Choosing

    public perform(): void {
        this.choice.choose(this.option);
    }

    // #endregion
}
