import type { Component } from "svelte";

import type { SettingsRow } from "@ohm/contracts";

// #region Types

/** What every row of a page is drawn with besides its control: the row itself, its words and whether it can change. */
export interface PlacedSettingsRow {
    readonly row: SettingsRow;
}

/** A line a row adds under its group, such as why the system could not say whether Ohm is the default browser. */
export interface SettingsRowFootnote {
    /** The line's words, or null while the row has nothing to add. */
    readonly text: string | null;
}

// #endregion

/**
 * A component and the props it is drawn with, chosen for one case of a
 * Settings row's control or hand-drawn surface by the core's generated
 * visitor, so the group that draws it needs neither the case nor its
 * component's type, as `MenuView` does for a menu's rows.
 */
export class SettingsControlView {
    // #region Variables

    public readonly component: Component<Record<string, unknown>>;
    public readonly props: Record<string, unknown>;

    /** The line the row adds under its group, where it has one. */
    public readonly footnote: SettingsRowFootnote | null;

    /** Whether the group frames the row inside a card, or lets a full-column surface draw its own groups. */
    public readonly isFramed: boolean;

    // #endregion

    // #region Constructors

    private constructor(
        component: Component<Record<string, unknown>>,
        props: Record<string, unknown>,
        footnote: SettingsRowFootnote | null,
        isFramed: boolean,
    ) {
        this.component = component;
        this.props = props;
        this.footnote = footnote;
        this.isFramed = isFramed;
    }

    // #endregion

    // #region Actions - Making

    /**
     * A row's `component` drawn with `props`; the group adds the row as it
     * draws it. The cast forgets the props' type only once they are checked
     * against the component's own, less the row the group always supplies.
     */
    public static row<P extends PlacedSettingsRow>(
        component: Component<P>,
        props: Omit<P, keyof PlacedSettingsRow>,
        footnote: SettingsRowFootnote | null = null,
    ): SettingsControlView {
        return new SettingsControlView(
            component as unknown as Component<Record<string, unknown>>,
            props,
            footnote,
            true,
        );
    }

    /** A full-column or full-bleed surface drawn without an outer card wrapper. */
    public static unframed<P extends PlacedSettingsRow>(
        component: Component<P>,
        props: Omit<P, keyof PlacedSettingsRow>,
        footnote: SettingsRowFootnote | null = null,
    ): SettingsControlView {
        return new SettingsControlView(
            component as unknown as Component<Record<string, unknown>>,
            props,
            footnote,
            false,
        );
    }

    // #endregion
}
