import { SettingsLabel, type SettingsPageSection, type SettingsRow, TextFormat } from "@ohm/contracts";
import { motion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import type { SettingsControlView } from "./SettingsControlView";
import type { SettingsPageModel } from "./SettingsPageModel.svelte";

// #region Types

/** One row of the group and the component its control is drawn with. */
export interface SettingsGroupRow {
    readonly row: SettingsRow;
    readonly view: SettingsControlView;
}

// #endregion

/**
 * One group of a Settings page the core describes, as the Mac's grouped form
 * draws a section: its heading, its rows, each by the component its control
 * takes, the note under it, which is the core's, or else the line a row
 * drawn by hand adds there, as the default browser's status does, and the one
 * Reset on its header, as the Mac's `OhmSettingsGroup`, which keeps its
 * place on a titled header and shows while the core answers one.
 */
export class SettingsGroupModel {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;

    // #endregion

    // #region Variables

    private readonly section: SettingsPageSection;
    private readonly page: SettingsPageModel;

    /** The Reset's title, in the core's words. */
    public readonly resetTitle = SettingsLabel.reset.text;

    /** The group's rows, in the core's order. */
    public readonly rows: readonly SettingsGroupRow[];

    /** The group's heading, where it has one. */
    public get title(): string | undefined {
        return this.section.title ?? undefined;
    }

    /** The note under the group, where it has one. */
    public get footer(): string | undefined {
        return (
            this.section.footer ??
            this.rows.map((entry) => entry.view.footnote?.text).find((text) => text !== undefined && text !== null) ??
            undefined
        );
    }

    /** Whether every row of the group is disabled by the core, so the whole group waits. */
    public get isDisabled(): boolean {
        return this.rows.length > 0 && this.rows.every((entry) => !entry.row.isEnabled);
    }

    /** Whether the group's header holds the Reset's place: a titled header always does, so it never moves. */
    public get keepsResetPlace(): boolean {
        return this.title !== undefined || this.showsReset;
    }

    /** Whether the Reset shows, which it does while a row the group puts back has moved. */
    public get showsReset(): boolean {
        return this.section.reset !== null;
    }

    /** The Reset's accessible name, which names the group. */
    public get resetName(): string {
        return SettingsGroupModel.textFormat.format(SettingsLabel.resetGroupToDefaults.text, [this.title ?? ""]);
    }

    /** How the Reset fades as it shows and hides, as the Mac's animates with `OhmMotion.surface`. */
    public get fade(): string {
        return Timed.transitionStyle("opacity", motion.surface);
    }

    /** Whether the group is only its note, as a group the core describes with no rows is, which draws no card. */
    public get isNoteOnly(): boolean {
        return this.rows.length === 0;
    }

    /** Whether the group wraps its rows in a card, or lets an unframed surface draw its own layout. */
    public get isFramed(): boolean {
        return this.title !== undefined || this.footer !== undefined || this.rows.some((entry) => entry.view.isFramed);
    }

    // #endregion

    // #region Constructors

    public constructor(section: SettingsPageSection, page: SettingsPageModel) {
        this.section = section;
        this.page = page;
        this.rows = section.rows.map((row) => ({ row, view: page.controls.of(row.control) }));
    }

    // #endregion

    // #region Actions - Reset

    /** Puts back every row of the group that moved, as its Reset commits. */
    public reset(): void {
        if (this.section.reset) this.page.commit(this.section.reset);
    }

    // #endregion
}
