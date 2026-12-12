import type { Component } from "svelte";

/**
 * The SVG definition a gradient fill's paint names, as the component that
 * draws it inside an SVG's `<defs>` with the geometry it takes, chosen for one
 * case of the core's `DrawnFill` by `SvgFillPaint`, so `FillDefinition` needs
 * neither the case nor its component's type.
 */
export class FillDefinitionView {
    // #region Variables

    /** The name the fill's paint refers to the definition by. */
    public readonly id: string;
    public readonly component: Component<Record<string, unknown>>;
    public readonly props: Record<string, unknown>;

    /** The SVG paint that names the definition. */
    public get paint(): string {
        return `url(#${this.id})`;
    }

    // #endregion

    // #region Constructors

    private constructor(id: string, component: Component<Record<string, unknown>>, props: Record<string, unknown>) {
        this.id = id;
        this.component = component;
        this.props = props;
    }

    // #endregion

    // #region Actions - Making

    /** The definition `id`, drawn by `component` with `props`, which it takes in their exact type. */
    public static of<P extends Record<string, unknown>>(
        id: string,
        component: Component<P>,
        props: P,
    ): FillDefinitionView {
        return new FillDefinitionView(id, component as unknown as Component<Record<string, unknown>>, props);
    }

    // #endregion
}
