import { untrack } from "svelte";
import type { TransitionConfig } from "svelte/transition";

import { DesignLayout } from "@ohm/contracts";

import { SpecialKey } from "../../core/SpecialKey";
import type { PaletteInteraction } from "../PaletteInteraction.svelte";
import type { PaletteMorph, PaletteParts } from "../PaletteMorph.svelte";
import { PaletteListView } from "./PaletteListView";
import { PaletteResultArea } from "./PaletteResultArea";

// #region Types

/** What the overlay is given: the palette it shows, and the morph that carries it in and out of the address field. */
export interface PaletteOverlayProps {
    readonly model: PaletteInteraction;
    readonly morph: PaletteMorph;
}

// #endregion

/**
 * The command palette over a window, as the Mac's overlay shows it: a scrim
 * over the whole window, and the card centered over the page, its top edge
 * where a card with its tallest results would sit centered, growing only
 * downward. It grows out of the sidebar's address field and shrinks back
 * into it (`PaletteMorph`), its glass apart from its contents so each keeps
 * its own pace. Make it during the overlay's initialization.
 */
export class PaletteOverlay {
    // #region Variables

    private readonly props: PaletteOverlayProps;
    /** Where the card drops into the address field, while it does. */
    private readonly drop: PaletteMorph["drop"];
    /** The area the card lays out in, as the morph measured it. */
    private readonly size: PaletteMorph["size"];
    /** How much of the results' height the provider chips take. */
    private readonly chips: number;
    /** How tall the results stand while the card rests. */
    private readonly resultsHeight: number;
    /** Whether the palette has begun coming in. */
    private opened: boolean;
    /** Whether the palette has begun going, so a palette reopened during its outro comes back from where it stands. */
    private leaving: boolean;

    /** The area the card lays out in, which the morph measures. */
    public area: HTMLDivElement | undefined;
    public scrim: HTMLDivElement | undefined;
    public card: HTMLDivElement | undefined;
    public glass: HTMLDivElement | undefined;
    public reveal: HTMLDivElement | undefined;
    public contents: HTMLDivElement | undefined;

    /** Whether the card is laid out where it rests: the palette comes in only then, the scrim waiting unseen. */
    public readonly laidOut: boolean;

    /** Whether the palette is dropping back into the address field, laid out as the field is. */
    public readonly dropping: boolean;

    /** The address field's corner radius, while the palette drops into it. */
    public readonly addressRadius: string | undefined;

    /** The card's width, in pixels. */
    public readonly cardWidth: number;

    /** A centered overlay keeps its full height while query results and chips change. */
    public readonly cardHeight: string | undefined;

    /** The card's left edge, as CSS, while it drops into the field; centered otherwise. */
    public readonly cardLeft: string | undefined;

    /** How far below the area's top the card stands, in pixels. */
    public readonly cardTop: number;

    /** How tall the results stand, or how far they may grow while the card drops into the field. */
    public readonly resultArea: PaletteResultArea;

    /**
     * It leaves once it has shrunk back into the field, or faded where it
     * rests: the palette stays for as long as the last part of the morph takes
     * to land. Deferred, so Svelte asks again each time it is taken away.
     */
    public readonly leave: (node: Element) => () => TransitionConfig;

    // #endregion

    // #region Constructors

    /** Shows `props.model` over the window, carried by `props.morph`. */
    public constructor(props: PaletteOverlayProps) {
        this.props = props;
        this.opened = false;
        this.leaving = false;
        this.area = $state();
        this.scrim = $state();
        this.card = $state();
        this.glass = $state();
        this.reveal = $state();
        this.contents = $state();
        const metrics = PaletteListView.metrics;
        this.drop = $derived(props.morph.drop);
        this.size = $derived(props.morph.size);
        this.chips = $derived(props.model.chips.length ? DesignLayout.paletteChipStrip.points : 0);
        this.resultsHeight = $derived(
            Math.max(
                metrics.minimumResultAreaHeight,
                Math.min(metrics.maximumResultAreaHeight, this.size.height - metrics.reservedHeight),
            ),
        );
        this.laidOut = $derived(this.size.width > 0);
        this.dropping = $derived(!!this.drop);
        this.addressRadius = $derived(this.drop?.radius);
        this.cardWidth = $derived(
            this.drop?.width ??
                Math.min(metrics.maximumCardWidth, Math.max(0, this.size.width - 2 * metrics.cardPadding)),
        );
        this.cardHeight = $derived(
            this.dropping ? undefined : `${metrics.fieldHeight + this.resultsHeight + metrics.dividerHeight}px`,
        );
        this.cardLeft = $derived(this.drop ? `${this.drop.left}px` : undefined);
        this.cardTop = $derived(
            this.drop?.top ??
                Math.max(metrics.cardPadding, (this.size.height - (metrics.fieldHeight + this.resultsHeight)) / 2),
        );
        this.resultArea = $derived(
            this.drop
                ? PaletteResultArea.growing(Math.max(0, this.drop.results - this.chips))
                : PaletteResultArea.fixed(this.resultsHeight - this.chips),
        );
        this.leave = (): (() => TransitionConfig) => () => this.depart();
        $effect(() => {
            const element = this.area;
            if (element) return untrack(() => props.morph.measure(element));
        });
        $effect(() => {
            const found = this.parts();
            // Svelte can reuse the departing layer for a palette reopened during its outro.
            void props.model;
            untrack(() => this.come(found));
        });
        $effect(() => {
            props.morph.overlayPresent = true;
            return (): void => {
                props.morph.overlayPresent = false;
                props.morph.release();
            };
        });
    }

    // #endregion

    // #region Actions - Coming and going

    /** Lets Escape dismiss the palette when a control other than the field holds focus. */
    public keyDown(event: KeyboardEvent): void {
        if (event.defaultPrevented || event.isComposing || !SpecialKey.escape.matches(event)) return;
        event.preventDefault();
        event.stopPropagation();
        this.props.model.dismiss();
    }

    /** The palette's parts, once every one is in the DOM. */
    private parts(): PaletteParts | null {
        const { scrim, card, glass, reveal, contents } = this;
        return scrim && card && glass && reveal && contents ? { scrim, card, glass, reveal, contents } : null;
    }

    /** Brings the palette in once its parts are there, keeping the scrim unseen until they are. */
    private come(found: PaletteParts | null): void {
        if (this.opened && !this.leaving) return;
        if (!found) {
            this.scrim?.style.setProperty("opacity", "0");
            return;
        }
        this.opened = true;
        this.props.morph.openPalette(found, this.leaving);
        this.leaving = false;
    }

    /** Takes the palette away, answering a transition as long as the morph's last part takes to land. */
    private depart(): TransitionConfig {
        const found = this.parts();
        if (!found || !this.opened) return { duration: 0 };
        // Leaving runs once, as the palette is taken away.
        this.leaving = true;
        return { duration: this.props.morph.closePalette(found) };
    }

    // #endregion
}
