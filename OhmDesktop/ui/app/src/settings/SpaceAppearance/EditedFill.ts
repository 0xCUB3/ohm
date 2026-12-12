import type { ColorFill, DrawnFill } from "@ohm/contracts";

/**
 * A fill the appearance editor's color well edits, as the Mac's
 * `OhmColorWell` binds one: one of a look's wells or one of its ohm's
 * layers. It shows the fill as the core drew it and hands each fill its color
 * popover makes back to the editor, which the core applies.
 */
export abstract class EditedFill {
    // #region Abstract Methods

    /** What the well and its popover are called. */
    public abstract get title(): string;

    /** The fill as the core drew it, or null before it has. */
    public abstract get drawn(): DrawnFill | null;

    /** Whether the fill shown is the person's latest, with nothing of theirs still on its way to the core. */
    public abstract get isSettled(): boolean;

    /** The look's texture where the well's popover shows it, or null where it does not. */
    public abstract get texture(): number | null;

    /** Hands the editor `fill`, one of the popover's steps. */
    public abstract commit(fill: ColorFill): void;

    /** Moves the look's texture, one of the popover's steps. */
    public abstract changeTexture(textureStrength: number): void;

    // #endregion
}
