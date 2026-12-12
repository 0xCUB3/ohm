/** A color editor arrow key and the direction it steps a value. */
export class ColorEditorArrow {
    // #region Static Variables

    /** The right arrow steps forward. */
    public static readonly right = new ColorEditorArrow("ArrowRight", 1);
    /** The up arrow steps forward. */
    public static readonly up = new ColorEditorArrow("ArrowUp", 1);
    /** The left arrow steps backward. */
    public static readonly left = new ColorEditorArrow("ArrowLeft", -1);
    /** The down arrow steps backward. */
    public static readonly down = new ColorEditorArrow("ArrowDown", -1);
    /** The keys the color editors handle. */
    public static readonly all = [
        ColorEditorArrow.right,
        ColorEditorArrow.up,
        ColorEditorArrow.left,
        ColorEditorArrow.down,
    ];

    // #endregion

    // #region Variables

    private readonly name: string;
    /** The multiplier for the editor's step. */
    public readonly direction: number;

    // #endregion

    // #region Constructors

    private constructor(name: string, direction: number) {
        this.name = name;
        this.direction = direction;
    }

    // #endregion

    // #region Actions - Lookup

    /** Finds a color editor arrow by its DOM key name. */
    public static named(name: string): ColorEditorArrow | undefined {
        return ColorEditorArrow.all.find((key) => key.name === name);
    }

    // #endregion
}
