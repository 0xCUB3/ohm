import {
    ApplyHouse,
    LookChoices,
    type LookChoicesAnswer,
    type LookTiles,
    type LookTilesAnswer,
    PaletteEdit,
    type SpaceBranding,
    type SpaceHouse,
    SpaceIconStyle,
    type SpaceLookEdit,
    type SpacePaint,
    type SpacePalette,
} from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import { CoreAnswer } from "../../core/CoreAnswer.svelte";
import type { HeldAnswer } from "../../core/HeldAnswer.svelte";
import type { PreparedAnswer } from "../../core/PreparedAnswer";
import type { Session } from "../../Session";

/**
 * A look the appearance editor edits, as the Mac's BrowserOhmForge holds
 * one: a Space's, which changes through the core (`SpaceAppearanceModel`), or
 * Setup's draft of one, which is not a Space (`SetupLookEditor`). Every color
 * rule is the core's: an edit is a `SpaceLookEdit` the core makes, a house is
 * applied by the core (`ApplyHouse`), what the look wears and offers comes
 * from `LookChoices`, and the house and palette tiles from `LookTiles`, which
 * the window holds for its session. This object holds the look's choices and
 * hands the core each change.
 * Construct it while a component initializes.
 */
export abstract class LookEditor {
    // #region Variables

    protected readonly core: OhmKernel;
    private readonly choicesAnswer: CoreAnswer<LookChoices>;
    private readonly tilesAnswer: HeldAnswer<LookTiles>;

    /** What the look wears and offers, or null before the core has answered for a first look. */
    public get choices(): LookChoicesAnswer | null {
        return this.choicesAnswer.current;
    }

    /** Whether `choices` answer the look shown now rather than one before it. */
    public get choicesAreCurrent(): boolean {
        return this.choicesAnswer.answeredQuestion?.look === this.look;
    }

    /** What every house and palette tile draws, as the window holds it from its first frame. */
    public get tiles(): LookTilesAnswer {
        return this.tilesAnswer.current;
    }

    // #endregion

    // #region Constructors

    /** A look edited through `session`'s core, starting from its choices asked before it showed (`prepared`), if any. */
    protected constructor(session: Session, prepared: PreparedAnswer<LookChoices> | null = null) {
        this.core = session.core;
        this.choicesAnswer = new CoreAnswer(session, () => LookChoices({ look: this.look }), prepared);
        this.tilesAnswer = session.presentedCatalogs.looks;
    }

    // #endregion

    // #region Abstract Methods

    /** The look as it is shown now. */
    public abstract get look(): SpaceBranding;

    /** What a drawing of the look needs, as the core works it out, or null before it has. */
    public abstract get paint(): SpacePaint | null;

    /** Whether every change handed on has reached the look shown, so it is the person's latest. */
    public abstract get isSettled(): boolean;

    /** Makes `edit` to the look at once, one step to undo. */
    public abstract edit(edit: SpaceLookEdit): void;

    /** Makes `edit`, one of a drag's, at most once a frame; the drag is one step to undo. */
    public abstract editDragging(edit: SpaceLookEdit): void;

    /** Moves the look's texture to `textureStrength`, one of a drag's steps. */
    public abstract dragTexture(textureStrength: number): void;

    /** Saves `look` whole, one step to undo. */
    public abstract write(look: SpaceBranding): void;

    // #endregion

    // #region Actions - Choices

    /** Applies `palette`, as a palette tile does. */
    public choosePalette(palette: SpacePalette): void {
        this.edit(PaletteEdit({ palette }));
    }

    /** Starts the look over from `house`, as the core applies a house, as its tile does. */
    public async applyHouse(house: SpaceHouse): Promise<void> {
        try {
            const applied = await this.core.query(ApplyHouse({ branding: this.look, house }));
            this.write(applied.branding);
        } catch {
            // A look the core refuses to apply a house to stays as it is.
        }
    }

    /** Draws the look's icon as its ohm again, as the icon picker's Ohm does. */
    public wearOhm(): void {
        this.write({ ...this.look, iconStyle: SpaceIconStyle.layeredOhm, hasCustomAppearance: true });
    }

    // #endregion
}
