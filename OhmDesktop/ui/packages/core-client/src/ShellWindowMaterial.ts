/** A system backdrop the desktop frame can draw behind its client area. */
export class ShellWindowMaterial {
    // #region Static Variables

    public static readonly acrylic = new ShellWindowMaterial("acrylic");
    public static readonly mica = new ShellWindowMaterial("mica");

    // #endregion

    // #region Variables

    public readonly name: string;

    // #endregion

    // #region Constructors

    private constructor(name: string) {
        this.name = name;
    }

    // #endregion
}
