/**
 * What kind of media a page's context menu was opened on, as Chromium
 * describes it (`MediaTypeName` in `ohm_page_menu.cc`), or `none`.
 */
export class ShellPageMediaType {
    // #region Static Variables

    public static readonly none = new ShellPageMediaType("none");
    public static readonly image = new ShellPageMediaType("image");
    public static readonly video = new ShellPageMediaType("video");
    public static readonly audio = new ShellPageMediaType("audio");
    public static readonly canvas = new ShellPageMediaType("canvas");
    public static readonly file = new ShellPageMediaType("file");
    public static readonly plugin = new ShellPageMediaType("plugin");

    /** Every media type the shell names. */
    public static readonly all: readonly ShellPageMediaType[] = [
        ShellPageMediaType.none,
        ShellPageMediaType.image,
        ShellPageMediaType.video,
        ShellPageMediaType.audio,
        ShellPageMediaType.canvas,
        ShellPageMediaType.file,
        ShellPageMediaType.plugin,
    ];

    // #endregion

    // #region Variables

    /** The media type's wire spelling. */
    public readonly name: string;

    // #endregion

    // #region Constructors

    private constructor(name: string) {
        this.name = name;
    }

    // #endregion

    // #region Actions - Lookup

    /** The media type the shell named, or `none` for one this interface doesn't know. */
    public static named(name: string): ShellPageMediaType {
        return ShellPageMediaType.all.find((type) => type.name === name) ?? ShellPageMediaType.none;
    }

    // #endregion
}
