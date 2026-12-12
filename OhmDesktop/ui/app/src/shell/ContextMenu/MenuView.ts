import type { Component } from "svelte";

import type { MenuPanel } from "./MenuPanel.svelte";

// #region Types

/** What every row of a panel is drawn with besides its row: the panel it stands in and its place there. */
export interface PlacedMenuRow {
    readonly panel: MenuPanel;
    readonly index: number;
}

// #endregion

/**
 * A component and the props it is drawn with, chosen for one case of a menu's
 * rows or icons, so the panel that draws it needs neither the case nor its
 * component's type, as `UtilityView` does for a utility list's rows.
 */
export class MenuView {
    // #region Variables

    public readonly component: Component<Record<string, unknown>>;
    public readonly props: Record<string, unknown>;

    // #endregion

    // #region Constructors

    private constructor(component: Component<Record<string, unknown>>, props: Record<string, unknown>) {
        this.component = component;
        this.props = props;
    }

    // #endregion

    // #region Actions - Making

    /**
     * `component` drawn with `props`, which it takes in their exact type. The
     * cast forgets the props' type only once they are checked against
     * `component` here, so whatever draws the view hands it the props it was
     * made for.
     */
    public static of<P extends Record<string, unknown>>(component: Component<P>, props: P): MenuView {
        return new MenuView(component as unknown as Component<Record<string, unknown>>, props);
    }

    /**
     * A row's `component` drawn with `props`; the panel adds where the row
     * stands as it draws it. The cast is sound for the same reason as `of`'s:
     * `props` are checked against the component's own, less the two the
     * panel always supplies.
     */
    public static row<P extends PlacedMenuRow>(component: Component<P>, props: Omit<P, keyof PlacedMenuRow>): MenuView {
        return new MenuView(component as unknown as Component<Record<string, unknown>>, props);
    }

    // #endregion
}
