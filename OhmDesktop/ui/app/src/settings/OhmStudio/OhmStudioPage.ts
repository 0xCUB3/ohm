import { OhmStudioStep } from "@ohm/contracts";

import type { OhmChoice } from "./OhmChoice";
import type { OhmStudioModel } from "./OhmStudioModel.svelte";

/**
 * What each of the core's Ohm Studio steps shows, as the Mac's
 * BrowserOhmForge lays them out: a gallery of the ohm wearing each part
 * the core says the step offers (`LookChoices`), Shape, Field, Band and
 * Border; the finishes; or, for
 * Emblem, its source and arrangement instead of a gallery. The one place a
 * step is paired with what the interface draws for it.
 */
export class OhmStudioPage {
    // #region Static Variables

    public static readonly shape = new OhmStudioPage(OhmStudioStep.shape, (studio) =>
        studio.parts(
            (choices) => choices.shapes,
            (ohm) => ohm.backplate,
            (ohm, backplate) => ({ ...ohm, backplate }),
        ),
    );

    public static readonly field = new OhmStudioPage(OhmStudioStep.field, (studio) =>
        studio.parts(
            (choices) => choices.fields,
            (ohm) => ohm.fieldDivision,
            (ohm, fieldDivision) => ({ ...ohm, fieldDivision }),
        ),
    );

    public static readonly band = new OhmStudioPage(OhmStudioStep.band, (studio) =>
        studio.parts(
            (choices) => choices.bands,
            (ohm) => ohm.ordinary,
            (ohm, ordinary) => ({ ...ohm, ordinary }),
        ),
    );

    public static readonly emblem = new OhmStudioPage(OhmStudioStep.emblem, () => null);

    public static readonly border = new OhmStudioPage(OhmStudioStep.border, (studio) =>
        studio.parts(
            (choices) => choices.borders,
            (ohm) => ohm.trim,
            (ohm, trim) => ({ ...ohm, trim }),
        ),
    );

    public static readonly finish = new OhmStudioPage(OhmStudioStep.finish, (studio) => studio.finishes());

    public static readonly all: readonly OhmStudioPage[] = [
        OhmStudioPage.shape,
        OhmStudioPage.field,
        OhmStudioPage.band,
        OhmStudioPage.emblem,
        OhmStudioPage.border,
        OhmStudioPage.finish,
    ];

    // #endregion

    // #region Variables

    /** The core's step this page shows. */
    public readonly step: OhmStudioStep;
    private readonly gallery: (studio: OhmStudioModel) => readonly OhmChoice[] | null;

    // #endregion

    // #region Constructors

    private constructor(step: OhmStudioStep, gallery: (studio: OhmStudioModel) => readonly OhmChoice[] | null) {
        this.step = step;
        this.gallery = gallery;
    }

    // #endregion

    // #region Actions - Lookup

    /** The page that shows `step`. */
    public static of(step: OhmStudioStep): OhmStudioPage {
        return OhmStudioPage.all.find((page) => page.step === step) ?? OhmStudioPage.shape;
    }

    // #endregion

    // #region Actions - Gallery

    /** The tiles `studio`'s step shows, or null where the step shows the emblem's controls instead. */
    public choices(studio: OhmStudioModel): readonly OhmChoice[] | null {
        return this.gallery(studio);
    }

    // #endregion
}
