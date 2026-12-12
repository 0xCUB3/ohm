import type { Component } from "svelte";

/**
 * The component that draws the window's current question on its sheet, the
 * props it is drawn with and the question's key, which the sheet stays keyed
 * by while the question shows, as `QuestionDetail` is for what a question
 * draws under its message.
 */
export class QuestionView {
    // #region Variables

    /** The question's key (`SheetQuestion.key`). */
    public readonly key: object | string;
    public readonly component: Component<Record<string, unknown>>;
    public readonly props: Record<string, unknown>;

    // #endregion

    // #region Constructors

    private constructor(
        key: object | string,
        component: Component<Record<string, unknown>>,
        props: Record<string, unknown>,
    ) {
        this.key = key;
        this.component = component;
        this.props = props;
    }

    // #endregion

    // #region Actions - Making

    /**
     * `component` drawn with `props` for the question `key` names. The cast
     * forgets the props' type only once they are checked against `component`
     * here, so the sheet hands it the props it was made for.
     */
    public static of<P extends Record<string, unknown>>(
        key: object | string,
        component: Component<P>,
        props: P,
    ): QuestionView {
        return new QuestionView(key, component as unknown as Component<Record<string, unknown>>, props);
    }

    // #endregion
}
