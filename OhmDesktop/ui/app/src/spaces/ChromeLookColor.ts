/** A stylesheet color that changes with the Space behind window chrome. */
export class ChromeLookColor {
    // #region Static Variables

    /** The channels consumed by other CSS colors. */
    public static readonly primary = new ChromeLookColor("--primary-rgb", true);

    /** The colors in the order the existing frame paints them. */
    public static readonly all = [
        ChromeLookColor.primary,
        new ChromeLookColor("--fg"),
        new ChromeLookColor("--fg-secondary"),
        new ChromeLookColor("--surface"),
        new ChromeLookColor("--surface-selected"),
        new ChromeLookColor("--surface-border"),
        new ChromeLookColor("--field"),
        new ChromeLookColor("--sidebar-glass"),
        new ChromeLookColor("--sidebar-glass-hover"),
    ] as const;

    // #endregion

    // #region Variables

    /** The custom property the stylesheet reads. */
    public readonly name: string;

    private readonly channelsOnly: boolean;

    // #endregion

    // #region Constructors

    private constructor(name: string, channelsOnly = false) {
        this.name = name;
        this.channelsOnly = channelsOnly;
    }

    // #endregion

    // #region Actions - Blending

    /** Finds the property by its CSS name. */
    public static named(name: string): ChromeLookColor | undefined {
        return ChromeLookColor.all.find((color) => color.name === name);
    }

    /** Mixes the two palettes' channels and writes the syntax this property expects. */
    public mix(from: readonly number[], to: readonly number[], fraction: number): string {
        const mixed = from.map((value, index) => value + (to[index] - value) * fraction);
        const [r, g, b, a] = [
            Math.round(mixed[0]),
            Math.round(mixed[1]),
            Math.round(mixed[2]),
            Math.round(mixed[3] * 1000) / 1000,
        ];
        return this.channelsOnly ? `${r} ${g} ${b}` : `rgb(${r} ${g} ${b} / ${a})`;
    }

    // #endregion
}
