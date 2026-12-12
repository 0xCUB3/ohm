import type { ShellPageMenuParams } from "./ShellModels";

/**
 * Which of Chromium's rows in a page's context menu Ohm knows a row as
 * (`RoleFor` in `ohm_page_menu.cc`), so the window can place it, give it
 * its icon, or run it itself, as Copy Link Address runs through Super Copy.
 * A row with no role shows as Chromium describes it, with `unknownSymbol`.
 * A row that copies an address names the address, which leaves Ohm
 * through Super Copy (the core's `PreparedCopiedLink`) instead of Chromium.
 */
export class ShellPageMenuRole {
    // #region Static Variables

    public static readonly spellingSuggestion = new ShellPageMenuRole("spellingSuggestion", "pencil");
    public static readonly openLinkInNewTab = new ShellPageMenuRole("openLinkInNewTab", "plus.square.on.square");
    public static readonly saveLinkAs = new ShellPageMenuRole("saveLinkAs", "square.and.arrow.down");
    public static readonly copyLinkAddress = new ShellPageMenuRole(
        "copyLinkAddress",
        "link",
        (params) => params.linkUrl,
    );
    public static readonly copyLinkText = new ShellPageMenuRole("copyLinkText", "doc.on.doc");
    public static readonly openImageInNewTab = new ShellPageMenuRole("openImageInNewTab", "photo");
    public static readonly saveImageAs = new ShellPageMenuRole("saveImageAs", "square.and.arrow.down");
    public static readonly copyImage = new ShellPageMenuRole("copyImage", "doc.on.clipboard");
    public static readonly copyImageAddress = new ShellPageMenuRole(
        "copyImageAddress",
        "link",
        (params) => params.srcUrl,
    );
    public static readonly searchImage = new ShellPageMenuRole("searchImage", "text.magnifyingglass");
    public static readonly openMediaInNewTab = new ShellPageMenuRole("openMediaInNewTab", "plus.square.on.square");
    public static readonly saveMediaAs = new ShellPageMenuRole("saveMediaAs", "square.and.arrow.down");
    public static readonly copyMediaAddress = new ShellPageMenuRole(
        "copyMediaAddress",
        "link",
        (params) => params.srcUrl,
    );
    public static readonly copyVideoFrame = new ShellPageMenuRole("copyVideoFrame", "doc.on.clipboard");
    public static readonly loop = new ShellPageMenuRole("loop", "arrow.triangle.2.circlepath");
    public static readonly controls = new ShellPageMenuRole("controls", "slider.horizontal.3");
    public static readonly pictureInPicture = new ShellPageMenuRole("pictureInPicture", "macwindow.on.rectangle");
    public static readonly rotateClockwise = new ShellPageMenuRole("rotateClockwise", "arrow.clockwise");
    public static readonly rotateCounterclockwise = new ShellPageMenuRole(
        "rotateCounterclockwise",
        "arrow.counterclockwise",
    );
    public static readonly undo = new ShellPageMenuRole("undo", "arrow.uturn.backward");
    public static readonly redo = new ShellPageMenuRole("redo", "arrow.uturn.forward");
    public static readonly cut = new ShellPageMenuRole("cut", "scissors");
    public static readonly copy = new ShellPageMenuRole("copy", "doc.on.doc");
    public static readonly paste = new ShellPageMenuRole("paste", "doc.on.clipboard");
    public static readonly pasteAsPlainText = new ShellPageMenuRole("pasteAsPlainText", "clipboard");
    public static readonly delete = new ShellPageMenuRole("delete", "delete.left");
    public static readonly selectAll = new ShellPageMenuRole("selectAll", "text.cursor");
    public static readonly emoji = new ShellPageMenuRole("emoji", "face.smiling");
    public static readonly addToDictionary = new ShellPageMenuRole("addToDictionary", "plus.circle");
    public static readonly writingDirection = new ShellPageMenuRole("writingDirection", "arrow.left.arrow.right");
    public static readonly translate = new ShellPageMenuRole("translate", "translate");
    public static readonly back = new ShellPageMenuRole("back", "arrow.left");
    public static readonly forward = new ShellPageMenuRole("forward", "arrow.right");
    public static readonly reload = new ShellPageMenuRole("reload", "arrow.clockwise");
    public static readonly reloadFrame = new ShellPageMenuRole("reloadFrame", "arrow.clockwise");
    public static readonly savePage = new ShellPageMenuRole("savePage", "square.and.arrow.down");
    public static readonly print = new ShellPageMenuRole("print", "printer");
    public static readonly cast = new ShellPageMenuRole("cast", "tv");
    public static readonly viewSource = new ShellPageMenuRole("viewSource", "chevron.left.forwardslash.chevron.right");
    public static readonly inspect = new ShellPageMenuRole("inspect", "hammer");
    public static readonly exitFullScreen = new ShellPageMenuRole(
        "exitFullScreen",
        "arrow.down.right.and.arrow.up.left",
    );

    /** What a row of Chromium's wears when Ohm knows nothing of it, such as an extension's. */
    public static readonly unknownSymbol = "circle.dotted";

    /** Every role the shell gives a row. */
    public static readonly all: readonly ShellPageMenuRole[] = [
        ShellPageMenuRole.spellingSuggestion,
        ShellPageMenuRole.openLinkInNewTab,
        ShellPageMenuRole.saveLinkAs,
        ShellPageMenuRole.copyLinkAddress,
        ShellPageMenuRole.copyLinkText,
        ShellPageMenuRole.openImageInNewTab,
        ShellPageMenuRole.saveImageAs,
        ShellPageMenuRole.copyImage,
        ShellPageMenuRole.copyImageAddress,
        ShellPageMenuRole.searchImage,
        ShellPageMenuRole.openMediaInNewTab,
        ShellPageMenuRole.saveMediaAs,
        ShellPageMenuRole.copyMediaAddress,
        ShellPageMenuRole.copyVideoFrame,
        ShellPageMenuRole.loop,
        ShellPageMenuRole.controls,
        ShellPageMenuRole.pictureInPicture,
        ShellPageMenuRole.rotateClockwise,
        ShellPageMenuRole.rotateCounterclockwise,
        ShellPageMenuRole.undo,
        ShellPageMenuRole.redo,
        ShellPageMenuRole.cut,
        ShellPageMenuRole.copy,
        ShellPageMenuRole.paste,
        ShellPageMenuRole.pasteAsPlainText,
        ShellPageMenuRole.delete,
        ShellPageMenuRole.selectAll,
        ShellPageMenuRole.emoji,
        ShellPageMenuRole.addToDictionary,
        ShellPageMenuRole.writingDirection,
        ShellPageMenuRole.translate,
        ShellPageMenuRole.back,
        ShellPageMenuRole.forward,
        ShellPageMenuRole.reload,
        ShellPageMenuRole.reloadFrame,
        ShellPageMenuRole.savePage,
        ShellPageMenuRole.print,
        ShellPageMenuRole.cast,
        ShellPageMenuRole.viewSource,
        ShellPageMenuRole.inspect,
        ShellPageMenuRole.exitFullScreen,
    ];

    // #endregion

    // #region Variables

    /** The role's wire spelling. */
    public readonly name: string;

    /** The SF Symbol the row wears, as every row of a menu Ohm draws has one. */
    public readonly symbol: string;

    /** The address the row copies, from what the menu was opened on, or null for a row that copies none. */
    public readonly copies: ((params: ShellPageMenuParams) => string) | null;

    // #endregion

    // #region Constructors

    private constructor(name: string, symbol: string, copies: ((params: ShellPageMenuParams) => string) | null = null) {
        this.name = name;
        this.symbol = symbol;
        this.copies = copies;
    }

    // #endregion

    // #region Actions - Lookup

    /** The role the shell gave a row, or null for a row with none, or one this interface doesn't know. */
    public static named(name: string | undefined): ShellPageMenuRole | null {
        return ShellPageMenuRole.all.find((role) => role.name === name) ?? null;
    }

    // #endregion
}
