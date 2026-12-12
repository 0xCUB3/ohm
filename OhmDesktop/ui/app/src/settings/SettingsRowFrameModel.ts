import { SettingsLabel, type SettingsRow, TextFormat } from "@ohm/contracts";
import { motion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import type { SettingsPageModel } from "./SettingsPageModel.svelte";
import { SettingsResetLine } from "./SettingsResetLine";

/**
 * What every row of a Settings page the core describes draws around its
 * control, as the Mac's `OhmSettingRow`: the reset beside the title, which
 * keeps its slot there and shows only while the core answers one, named for
 * the row in the core's words, and offered again as "Reset to Default" in the
 * row's menu on the window's menu layer; and the quiet note the core puts
 * before the control, such as "Customized". Pressing the reset commits what
 * the core says it commits.
 */
export class SettingsRowFrameModel {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;

    // #endregion

    // #region Variables

    private readonly page: SettingsPageModel;

    /** How the reset fades as it shows and hides, as the Mac's reset animates with `OhmMotion.surface`. */
    public get fade(): string {
        return Timed.transitionStyle("opacity", motion.surface);
    }

    // #endregion

    // #region Constructors

    /** The frame of a row of `page`, whose commits and menu go to the page. */
    public constructor(page: SettingsPageModel) {
        this.page = page;
    }

    // #endregion

    // #region Actions - Reset

    /** Whether `row` shows its reset, which it does only while it has moved off its default. */
    public showsReset(row: SettingsRow): boolean {
        return row.reset !== null;
    }

    /** The reset's accessible name and help, which name the row. */
    public resetName(row: SettingsRow): string {
        return SettingsRowFrameModel.textFormat.format(SettingsLabel.resetSettingToDefault.text, [row.title]);
    }

    /** Puts `row` back as it ships, as its reset commits. */
    public reset(row: SettingsRow): void {
        if (row.reset) this.page.commit(row.reset);
    }

    /** Opens `row`'s menu where the person asked for it, offering its reset while it has one, as the Mac's row does. */
    public openMenu(row: SettingsRow, event: MouseEvent): void {
        const reset = row.reset;
        if (!reset || !row.isEnabled) return;
        event.preventDefault();
        event.stopPropagation();
        void this.page.menus.present({ clientX: event.clientX, clientY: event.clientY }, [
            new SettingsResetLine(this.page, reset),
        ]);
    }

    // #endregion
}
