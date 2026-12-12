/** A DOM keyboard key matched against `KeyboardEvent.key`, keeping each platform spelling in one place. */
export class KeyboardKey {
    // #region Static Variables

    public static readonly escape = new KeyboardKey("Escape");
    public static readonly enter = new KeyboardKey("Enter");
    public static readonly backspace = new KeyboardKey("Backspace");
    public static readonly delete = new KeyboardKey("Delete");
    public static readonly control = new KeyboardKey("Control");
    public static readonly shift = new KeyboardKey("Shift");
    public static readonly alt = new KeyboardKey("Alt");

    public static readonly all: readonly KeyboardKey[] = [
        KeyboardKey.escape,
        KeyboardKey.enter,
        KeyboardKey.backspace,
        KeyboardKey.delete,
        KeyboardKey.control,
        KeyboardKey.shift,
        KeyboardKey.alt,
    ];

    // #endregion

    // #region Variables

    public readonly name: string;

    // #endregion

    // #region Constructors

    private constructor(name: string) {
        this.name = name;
    }

    // #endregion

    // #region Actions - Matching

    public static named(name: string | null | undefined): KeyboardKey | undefined {
        return KeyboardKey.all.find((key) => key.name === name);
    }

    /** Whether `event` reports this key. */
    public matches(event: { readonly key: string }): boolean {
        return event.key === this.name;
    }

    // #endregion
}
