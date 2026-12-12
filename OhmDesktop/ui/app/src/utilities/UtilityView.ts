import type { Component } from "svelte";

/**
 * A component and the props it is drawn with, chosen for one case of a core
 * union by the union's generated visitor, so the place that draws it needs
 * neither the case nor its component's type.
 */
export class UtilityView {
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

    /** `component` drawn with `props`, which it takes in their exact type. */
    public static of<P extends Record<string, unknown>>(component: Component<P>, props: P): UtilityView {
        return new UtilityView(component as unknown as Component<Record<string, unknown>>, props);
    }

    // #endregion
}
