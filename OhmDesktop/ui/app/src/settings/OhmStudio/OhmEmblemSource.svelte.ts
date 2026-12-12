import type { OhmCharge, OhmChargeKind, OhmMonogramStyle } from "@ohm/contracts";

// #region Types

interface EmblemSourceDefaults {
    readonly text: string | null;
    readonly style: OhmMonogramStyle | null;
}

// #endregion

/** One core emblem source and the fields it remembers while the person tries other sources. */
export class OhmEmblemSource {
    // #region Variables

    private readonly defaults: EmblemSourceDefaults;

    /** The core's identity for this source. */
    public readonly kind: OhmChargeKind;
    /** The text last picked in this source, if it takes text. */
    public text: string | null;
    /** The last monogram style, if the source takes one. */
    public style: OhmMonogramStyle | null;

    // #endregion

    // #region Constructors

    /** Keeps the source's original fields as fallbacks for an incomplete charge. */
    public constructor(kind: OhmChargeKind, defaults: EmblemSourceDefaults) {
        this.kind = kind;
        this.defaults = defaults;
        this.text = $state(defaults.text);
        this.style = $state.raw(defaults.style);
    }

    // #endregion

    // #region Actions - Charge

    /** Takes the fields the ohm currently wears. */
    public restore(charge: OhmCharge): void {
        this.text = charge.text ?? this.defaults.text;
        if (this.defaults.style) this.style = charge.style ?? this.defaults.style;
    }

    /** Makes the charge for this source from its remembered fields. */
    public charge(): OhmCharge {
        return { kind: this.kind, symbol: null, text: this.text, style: this.style };
    }

    // #endregion
}
