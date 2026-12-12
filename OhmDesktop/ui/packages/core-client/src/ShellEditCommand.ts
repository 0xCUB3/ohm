/**
 * What the Edit menu runs in a page, as the page's own keys would: the
 * commands the shell's `editPage` operation takes (`ohm_desktop_ui.cc`),
 * as the Mac's Edit menu sends them to the page that has the keyboard. Each
 * names the document command that does the same in a field of the
 * interface's own.
 */
export class ShellEditCommand {
    // #region Static Variables

    public static readonly undo = new ShellEditCommand("undo", "undo", false);
    public static readonly redo = new ShellEditCommand("redo", "redo", false);
    public static readonly cut = new ShellEditCommand("cut", "cut", false);
    public static readonly copy = new ShellEditCommand("copy", "copy", false);
    public static readonly paste = new ShellEditCommand("paste", "paste", true);
    public static readonly pasteAsPlainText = new ShellEditCommand("pasteAsPlainText", "paste", true);
    public static readonly delete = new ShellEditCommand("delete", "delete", false);
    public static readonly selectAll = new ShellEditCommand("selectAll", "selectAll", false);

    /** Every edit command a page takes. */
    public static readonly all: readonly ShellEditCommand[] = [
        ShellEditCommand.undo,
        ShellEditCommand.redo,
        ShellEditCommand.cut,
        ShellEditCommand.copy,
        ShellEditCommand.paste,
        ShellEditCommand.pasteAsPlainText,
        ShellEditCommand.delete,
        ShellEditCommand.selectAll,
    ];

    // #endregion

    // #region Variables

    /** The command's wire spelling. */
    public readonly name: string;

    /** The `document.execCommand` command that does the same in a field of the interface's own. */
    public readonly documentCommand: string;

    /**
     * Whether the command puts the clipboard's text in, which a field of the
     * interface's own may refuse to read itself, so the shell reads it.
     */
    public readonly pastes: boolean;

    // #endregion

    // #region Constructors

    private constructor(name: string, documentCommand: string, pastes: boolean) {
        this.name = name;
        this.documentCommand = documentCommand;
        this.pastes = pastes;
    }

    // #endregion
}
