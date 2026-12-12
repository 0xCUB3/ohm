import {
    type ColorFill,
    type OhmLayer,
    OhmLayerFillEdit,
    type OhmLayerPaint,
    type OhmStudioStep,
    type DrawnFill,
} from "@ohm/contracts";

import { EditedFill } from "./EditedFill";
import type { LookEditor } from "./LookEditor.svelte";

/**
 * One of a ohm's color layers, as the Mac's `BrowserOhmForgeColors`
 * swatch edits it: the layer as the core shows it for the look
 * (`LookChoices`' ohm layers, with its caption, whether the ohm draws it
 * and the step that adds it), and a popover step handed on as a
 * `OhmLayerFillEdit`.
 */
export class OhmLayerFill extends EditedFill {
    // #region Variables

    private readonly editor: LookEditor;
    private readonly layer: OhmLayer;

    /** The layer as the core answered it for the look, or null before it has. */
    private get painted(): OhmLayerPaint | null {
        return this.editor.choices?.ohmLayers[this.layer.slot] ?? null;
    }

    public get title(): string {
        return this.painted?.title ?? this.layer.title;
    }

    public get drawn(): DrawnFill | null {
        return this.painted?.fill ?? null;
    }

    /** Settled once the core has answered the layers for the look the person's last step made. */
    public get isSettled(): boolean {
        return this.editor.isSettled && this.editor.choicesAreCurrent;
    }

    public get texture(): number | null {
        return null;
    }

    /** Whether the ohm draws the layer, so its swatch opens a popover rather than the step that adds it. */
    public get isDrawn(): boolean {
        return this.painted?.isDrawn ?? false;
    }

    /** What to do to draw the layer. */
    public get hint(): string {
        return this.painted?.enablingHint ?? this.layer.enablingHint;
    }

    /** The step that gives the ohm the layer. */
    public get enablingStep(): OhmStudioStep {
        return this.painted?.enablingStep ?? this.layer.enablingStep;
    }

    // #endregion

    // #region Constructors

    public constructor(editor: LookEditor, layer: OhmLayer) {
        super();
        this.editor = editor;
        this.layer = layer;
    }

    // #endregion

    // #region Actions - Editing

    public commit(fill: ColorFill): void {
        this.editor.editDragging(OhmLayerFillEdit({ layer: this.layer, fill }));
    }

    public changeTexture(): void {
        // A ohm layer's popover shows no texture.
    }

    // #endregion
}
