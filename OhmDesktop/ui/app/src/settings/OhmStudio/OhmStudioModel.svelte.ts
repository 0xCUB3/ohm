import {
    type OhmCharge,
    OhmChargeKind,
    type OhmChargeLayout,
    OhmFinishChoice,
    OhmStudioStep,
    type OhmSymbol,
    type LookChoicesAnswer,
    type SpaceBranding,
    type SpaceOhm,
    SpaceIconStyle,
    type SpacePaint,
} from "@ohm/contracts";

import type { Choice } from "../controls";
import type { PaintedLook, SpaceAppearanceModel } from "../SpaceAppearance/SpaceAppearanceModel.svelte";
import type { OhmChoice } from "./OhmChoice";
import { OhmFinishTile } from "./OhmFinishTile";
import { OhmPartChoice } from "./OhmPartChoice";
import { OhmStudioPage } from "./OhmStudioPage";

// #region Types

/** A part of a ohm a Ohm Studio step offers, as the core's ohm parts describe themselves. */
interface OhmPart {
    readonly name: string;
    readonly title: string;
}

// #endregion

/**
 * The Ohm section under More Customization, as the Mac's BrowserOhmForge
 * steps through a ohm: the core's steps (`OhmStudioStep.all`), the one
 * shown, which the page keeps as it moves between Spaces, as the Mac's
 * `forgeStep` does, and its gallery of the ohm wearing each part the core
 * offers, in its order (`LookChoices`), each finish, or the emblem's controls.
 * Its tiles draw from the editor's preview, which holds still while a drag
 * runs.
 */
export class OhmStudioModel {
    // #region Static Variables

    /** BrowserOhmForgeMetrics.tileOhmSize. */
    public static readonly tileOhm = 56;

    /** The step every Appearance page opens on: the one last shown, which outlives a page. */
    private static remembered: OhmStudioStep = OhmStudioStep.shape;

    // #endregion

    // #region Variables

    /** The steps, for the step bar. */
    public readonly steps: readonly Choice<OhmStudioStep>[] = OhmStudioStep.all.map((step) => ({
        value: step,
        label: step.title,
    }));

    private readonly editor: SpaceAppearanceModel;
    private shown = $state.raw<OhmStudioStep>(OhmStudioModel.remembered);

    /** The step shown. */
    public get step(): OhmStudioStep {
        return this.shown;
    }

    /** The tiles the step shows, or null where it shows the emblem's controls. */
    public get choices(): readonly OhmChoice[] | null {
        return OhmStudioPage.of(this.shown).choices(this);
    }

    /** What the tiles' ohms are drawn in: the preview's paint, since no tile changes a ohm's colors. */
    public get tilePaint(): SpacePaint {
        return this.editor.preview.paint;
    }

    /** The figure the Space's ohm bears, as the core says (`SpacePaint.charge`). */
    public get charge(): OhmCharge {
        return this.editor.paint.charge;
    }

    /** The figure the emblem's Source resets to. */
    public get defaultCharge(): OhmCharge {
        return this.editor.defaultCharge;
    }

    /** The arrangements the emblem offers, in the core's order, or none before the core has answered. */
    public get arrangements(): readonly OhmChargeLayout[] {
        return this.editor.choices?.arrangements ?? [];
    }

    // #endregion

    // #region Constructors

    public constructor(editor: SpaceAppearanceModel) {
        this.editor = editor;
    }

    // #endregion

    // #region Actions - Steps

    /** Shows `step`, which later pages open on. */
    public open(step: OhmStudioStep): void {
        OhmStudioModel.remembered = step;
        this.shown = step;
    }

    /** Makes the Space's look wear `choice`. */
    public choose(choice: OhmChoice): void {
        choice.choose(this.editor);
    }

    // #endregion

    // #region Actions - Galleries

    /**
     * The parts the core's `offered` says the step shows, in its order, each as
     * a tile of the ohm `read` and `write` reach it on; none before the core
     * has answered.
     */
    public parts<T extends OhmPart>(
        offered: (choices: LookChoicesAnswer) => readonly T[],
        read: (ohm: SpaceOhm) => T,
        write: (ohm: SpaceOhm, part: T) => SpaceOhm,
    ): readonly OhmChoice[] {
        const choices = this.editor.choices;
        if (!choices) return [];
        const worn = read(this.editor.look.ohm);
        const preview = this.editor.preview.look;
        return offered(choices).map(
            (part) =>
                new OhmPartChoice(
                    part.name,
                    part.title,
                    part === worn,
                    this.tile(preview, write(preview.ohm, part)),
                    write(this.editor.look.ohm, part),
                ),
        );
    }

    /** Each finish, the one the core says the ohm wears selected. */
    public finishes(): readonly OhmChoice[] {
        const preview = this.editor.preview.look;
        const worn = this.editor.choices?.wornFinish ?? null;
        return OhmFinishChoice.all.map(
            (finish) =>
                new OhmFinishTile(
                    finish,
                    finish === worn,
                    this.tile(preview, { ...preview.ohm, finish: finish.finish, depth: finish.depth }),
                ),
        );
    }

    /** The emblem gallery's tile for the heraldic `symbol`: the preview's ohm bearing it, in the preview's paint. */
    public emblemTile(symbol: OhmSymbol): PaintedLook {
        const preview = this.editor.preview;
        const figure: OhmCharge = { kind: OhmChargeKind.heraldic, symbol, text: null, style: null };
        return {
            look: this.tile(preview.look, { ...preview.look.ohm, symbol, charge: figure }),
            paint: { ...preview.paint, charge: figure },
        };
    }

    /** `look` drawn as a ohm wearing `ohm`, as a tile shows it. */
    private tile(look: SpaceBranding, ohm: SpaceOhm): SpaceBranding {
        return { ...look, iconStyle: SpaceIconStyle.layeredOhm, ohm };
    }

    // #endregion
}
