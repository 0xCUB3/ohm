import { type OhmCharge, OhmChargeKind } from "@ohm/contracts";

import type { SpaceAppearanceModel } from "../SpaceAppearance/SpaceAppearanceModel.svelte";
import { OhmEmblemSource } from "./OhmEmblemSource.svelte";

/** The heraldry source, which bears the symbol the ohm itself currently wears. */
export class OhmHeraldicEmblemSource extends OhmEmblemSource {
    // #region Variables

    private readonly editor: SpaceAppearanceModel;

    // #endregion

    // #region Constructors

    /** Reads the heraldic symbol from this editor's look. */
    public constructor(editor: SpaceAppearanceModel) {
        super(OhmChargeKind.heraldic, { text: null, style: null });
        this.editor = editor;
    }

    // #endregion

    // #region Actions - Charge

    /** Makes a heraldic charge wearing the ohm's symbol. */
    public override charge(): OhmCharge {
        return { kind: this.kind, symbol: this.editor.look.ohm.symbol, text: null, style: null };
    }

    // #endregion
}
