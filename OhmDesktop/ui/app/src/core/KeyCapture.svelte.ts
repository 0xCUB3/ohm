/**
 * Whether one of the interface's own fields is recording keys, such as a
 * shortcut being set in Settings, which then hears every key: the window
 * binds none while it does. Each window is its own document, so the document
 * keeps one.
 */
export class KeyCapture {
    // #region Static Variables

    public static readonly shared = new KeyCapture();

    // #endregion

    // #region Variables

    private recorders = $state(0);

    /** Whether a field records keys now. */
    public get isActive(): boolean {
        return this.recorders > 0;
    }

    // #endregion

    // #region Constructors

    private constructor() {}

    // #endregion

    // #region Actions - Recording

    /** A field starts recording keys; answers the call that ends it, which only counts once. */
    public begin(): () => void {
        this.recorders += 1;
        let ended = false;
        return (): void => {
            if (ended) return;
            ended = true;
            this.recorders -= 1;
        };
    }

    // #endregion
}
