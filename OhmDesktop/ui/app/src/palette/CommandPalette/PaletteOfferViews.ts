import type { Snippet } from "svelte";

import {
    type BrandColor,
    type PaletteAcceptMove,
    type PaletteCommandMove,
    type PaletteCommitMove,
    type PaletteCopyMove,
    type PaletteMove,
    type PaletteMovePerformer,
    type PaletteNativeOpenMove,
    type PaletteNextMove,
    type PaletteProviderMove,
    type PaletteScopeMove,
    type PaletteSettingsMove,
    type PaletteSpaceMove,
    performPaletteMove,
} from "@ohm/contracts";

// #region Types

/** The offer and the field snippet that renders it. */
export interface PaletteOffer {
    readonly draw: Snippet<[PaletteOffer]> | undefined;
    readonly provider?: PaletteProviderMove;
    readonly scope?: PaletteScopeMove;
}

/** The field's three offer presentations. */
export interface PaletteOfferRenderers {
    readonly provider: Snippet<[PaletteOffer]>;
    readonly scope: Snippet<[PaletteOffer]>;
    readonly completion: Snippet<[PaletteOffer]>;
}

// #endregion

/** Presents the core's Tab move, as BrowserCommandPaletteSearchField does on the Mac. */
export class PaletteOfferViews implements PaletteMovePerformer {
    // #region Variables

    private readonly renderers: PaletteOfferRenderers | null;
    private offer: PaletteOffer | null;

    // #endregion

    // #region Constructors

    /** Keeps the field's presentational snippets together. */
    public constructor(renderers: PaletteOfferRenderers | null) {
        this.renderers = renderers;
        this.offer = null;
    }

    // #endregion

    // #region Actions - Presentation

    /** Produces an offer only for moves shown beside the field. */
    public present(move: PaletteMove | null): PaletteOffer | null {
        this.offer = null;
        if (move) performPaletteMove(move, this);
        return this.offer;
    }

    /** Converts the provider's channels for the native CSS swatch. */
    public static tint(color: BrandColor): string {
        return `rgb(${this.channel(color.red)} ${this.channel(color.green)} ${this.channel(color.blue)})`;
    }

    private static channel(value: number): number {
        return Math.round(Math.min(Math.max(value, 0), 1) * 255);
    }

    /** Shows the Tab key that accepts the continuation. */
    public paletteAcceptMove(_move: PaletteAcceptMove): void {
        this.offer = { draw: this.renderers?.completion };
    }

    /** Shows the provider the Tab move enters. */
    public paletteProviderMove(move: PaletteProviderMove): void {
        this.offer = { draw: this.renderers?.provider, provider: move };
    }

    /** Shows the scope the Tab move enters. */
    public paletteScopeMove(move: PaletteScopeMove): void {
        this.offer = { draw: this.renderers?.scope, scope: move };
    }

    /** Commands are represented in the rows. */
    public paletteCommandMove(_move: PaletteCommandMove): void {}

    /** Commits are represented in the rows. */
    public paletteCommitMove(_move: PaletteCommitMove): void {}

    /** Copying is represented in the rows. */
    public paletteCopyMove(_move: PaletteCopyMove): void {}

    /** Native openings are represented in the rows. */
    public paletteNativeOpenMove(_move: PaletteNativeOpenMove): void {}

    /** Stepping through rows has no field offer. */
    public paletteNextMove(_move: PaletteNextMove): void {}

    /** Settings pages are represented in the rows. */
    public paletteSettingsMove(_move: PaletteSettingsMove): void {}

    /** Spaces are represented in the rows. */
    public paletteSpaceMove(_move: PaletteSpaceMove): void {}

    // #endregion
}
