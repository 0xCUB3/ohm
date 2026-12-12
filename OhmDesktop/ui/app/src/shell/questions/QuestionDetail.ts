import type { Component } from "svelte";

/**
 * A component and the props it is drawn with, which a question's sheet
 * draws under its message, as `MenuView` is for a menu's rows: the sheet
 * needs neither the component's type nor what it draws.
 */
export class QuestionDetail {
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
     * `component` here, so the sheet hands it the props it was made for.
     */
    public static of<P extends Record<string, unknown>>(component: Component<P>, props: P): QuestionDetail {
        return new QuestionDetail(component as unknown as Component<Record<string, unknown>>, props);
    }

    // #endregion
}
