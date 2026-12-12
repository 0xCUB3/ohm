import { type SettingsCommit, SettingsLabel } from "@ohm/contracts";

import { MenuLine } from "../shell/ContextMenu/MenuLine";
import { MenuView } from "../shell/ContextMenu/MenuView";
import type { SettingsPageModel } from "./SettingsPageModel.svelte";
import SettingsResetRowView from "./SettingsResetRowView.svelte";

/**
 * The "Reset to Default" item of a Settings row's menu, as the Mac's
 * `OhmSettingRow` offers it in its context menu: the core's words beside the
 * reset's arrow. Choosing it commits what the row's reset commits.
 */
export class SettingsResetLine extends MenuLine {
    // #region Variables

    private readonly page: SettingsPageModel;
    private readonly reset: SettingsCommit;

    // #endregion

    // #region Constructors

    /** The item that puts a row of `page` back with `reset`. */
    public constructor(page: SettingsPageModel, reset: SettingsCommit) {
        const title = SettingsLabel.resetToDefault.text;
        super(MenuView.row(SettingsResetRowView, { title }), title, true, false);
        this.page = page;
        this.reset = reset;
    }

    // #endregion

    // #region Actions - Choosing

    public perform(): void {
        this.page.commit(this.reset);
    }

    // #endregion
}
