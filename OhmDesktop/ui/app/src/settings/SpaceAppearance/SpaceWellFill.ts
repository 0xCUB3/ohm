import { type ColorFill, type DrawnFill, type SpaceWell, WellFillEdit } from "@ohm/contracts";

import { EditedFill } from "./EditedFill";
import type { LookEditor } from "./LookEditor.svelte";

/**
 * One of a look's color wells, Background, Accent or Pattern, as the Mac's
 * `BrowserOhmForgeSwatch` edits it: the core's drawing of the well, and a
 * popover step handed on as a `WellFillEdit`.
 */
export class SpaceWellFill extends EditedFill {
    // #region Variables

    private readonly editor: LookEditor;
    private readonly well: SpaceWell;
    private readonly showsTexture: boolean;

    public get title(): string {
        return this.well.title;
    }

    public get drawn(): DrawnFill | null {
        return this.editor.paint?.wells[this.well.slot] ?? null;
    }

    public get isSettled(): boolean {
        return this.editor.isSettled;
    }

    public get texture(): number | null {
        return this.showsTexture ? this.editor.look.textureStrength : null;
    }

    // #endregion

    // #region Constructors

    /** `well` of `editor`'s look; its popover shows the look's texture when `showsTexture` says so. */
    public constructor(editor: LookEditor, well: SpaceWell, showsTexture: boolean) {
        super();
        this.editor = editor;
        this.well = well;
        this.showsTexture = showsTexture;
    }

    // #endregion

    // #region Actions - Editing

    public commit(fill: ColorFill): void {
        this.editor.editDragging(WellFillEdit({ well: this.well, fill }));
    }

    public changeTexture(textureStrength: number): void {
        this.editor.dragTexture(textureStrength);
    }

    // #endregion
}
