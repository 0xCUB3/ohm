import {
    DesignLayout,
    PaletteLabel,
    type PaletteRankedRow,
    type ShortcutBinding,
    type TabState,
    TextFormat,
} from "@ohm/contracts";

import type { PaletteInteraction } from "../PaletteInteraction.svelte";

// #region Types

/** Window presentation data for a palette and its result rows. */
export interface PaletteProps {
    readonly model: PaletteInteraction;
    readonly bindings: readonly ShortcutBinding[];
    readonly tabs: readonly TabState[];
}

// #endregion

/** Gives the core's ordered rows their DOM identities, keyboard scroll and pointer movement. */
export class PaletteListView {
    // #region Static Variables

    /** The Mac's command palette dimensions in CSS pixels. */
    public static readonly metrics = {
        maximumResultAreaHeight: DesignLayout.paletteResultHeight.points,
        minimumResultAreaHeight: 82,
        reservedHeight: 117,
        fieldHeight: DesignLayout.paletteFieldHeight.points,
        cardPadding: 24,
        maximumCardWidth: DesignLayout.paletteWidth.points,
        minimumInlineWidth: DesignLayout.paletteInlineWidth.points,
        dividerHeight: DesignLayout.hairline.points,
    };

    // #endregion

    // #region Variables

    private readonly model: PaletteInteraction;
    private pressed: PaletteRankedRow | null;
    private point: { readonly x: number; readonly y: number } | null;

    /** The DOM ID of the list controlled by the field. */
    public readonly id: string;

    /** A stable announcement for this query's ranked options. */
    public get announcement(): string {
        if (!this.model.hasCurrentFrame) return "";
        const count = this.model.rows.length;
        if (count === 0) return PaletteLabel.noResults.text;
        if (count === 1) return PaletteLabel.oneResult.text;
        return TextFormat.shared.format(PaletteLabel.resultCount.text, [count]);
    }

    /** The current active descendant, when a current row is selected. */
    public get activeOption(): string | undefined {
        if (!this.model.hasCurrentFrame) return undefined;
        const selected = this.model.selectedId;
        const index = this.model.rows.findIndex((item) => item.id === selected);
        return index < 0 ? undefined : this.option(index);
    }

    // #endregion

    // #region Constructors

    /** Keeps the list's pointer samples for the lifetime of its palette. */
    public constructor(model: PaletteInteraction, id: string) {
        this.model = model;
        this.id = id;
        this.point = null;
        this.pressed = null;
    }

    // #endregion

    // #region Actions - Rows

    /** The DOM ID of a row, as the field names it. */
    public option(index: number): string {
        return `${this.id}-option-${index}`;
    }

    /** The position of the row in keyboard order. */
    public index(row: PaletteRankedRow): number {
        return this.model.rows.indexOf(row);
    }

    /** Scrolls only for keyboard movement. */
    public scroll(element: HTMLDivElement | undefined): void {
        const selected = this.activeOption;
        if (selected) element?.ownerDocument.getElementById(selected)?.scrollIntoView({ block: "nearest" });
    }

    /** Selects a current row only after the physical pointer moved. */
    public hover(row: PaletteRankedRow, event: MouseEvent): void {
        const previous = this.point;
        this.point = { x: event.clientX, y: event.clientY };
        if (previous?.x === event.clientX && previous.y === event.clientY) return;
        if (!previous && event.movementX === 0 && event.movementY === 0) return;
        this.model.hover(row);
    }

    /** Keeps the field focused and binds a pointer press to this row object. */
    public press(row: PaletteRankedRow, event: MouseEvent): void {
        event.preventDefault();
        this.pressed = row;
    }

    /** Activates a pointer press only if the same frame row still owns it. */
    public click(row: PaletteRankedRow, event: MouseEvent): void {
        const pressed = this.pressed;
        this.pressed = null;
        if (event.detail === 0 || pressed === row) this.model.activate(row);
    }

    // #endregion
}
