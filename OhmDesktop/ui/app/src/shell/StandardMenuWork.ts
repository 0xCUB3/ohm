import { StandardMenuAction } from "@ohm/contracts";
import { ShellEditCommand } from "@ohm/core-client";

import type { HostWindow } from "./HostWindow";
import type { WindowEditing } from "./WindowEditing";

// #region Types

/** What does a standard row's work in a window: its editing and the window the shell hosts. */
export interface StandardMenuTarget {
    readonly editing: WindowEditing;
    readonly window: HostWindow;
}

// #endregion

/**
 * What a desktop window does for each row of the platform's standard menus
 * the core lays out in its application menu (`StandardMenuAction`), as AppKit
 * does it for the Mac's: the Edit menu's rows edit where the keyboard was,
 * through the shell's Edit commands, Quit Ohm quits, and the rest arrange
 * the window. This is the one place each row meets its work.
 */
export class StandardMenuWork {
    // #region Static Variables

    public static readonly undo = StandardMenuWork.editing(StandardMenuAction.undo, ShellEditCommand.undo);
    public static readonly redo = StandardMenuWork.editing(StandardMenuAction.redo, ShellEditCommand.redo);
    public static readonly cut = StandardMenuWork.editing(StandardMenuAction.cut, ShellEditCommand.cut);
    public static readonly copy = StandardMenuWork.editing(StandardMenuAction.copy, ShellEditCommand.copy);
    public static readonly paste = StandardMenuWork.editing(StandardMenuAction.paste, ShellEditCommand.paste);
    public static readonly pasteAndMatchStyle = StandardMenuWork.editing(
        StandardMenuAction.pasteAndMatchStyle,
        ShellEditCommand.pasteAsPlainText,
    );
    public static readonly delete = StandardMenuWork.editing(StandardMenuAction.delete, ShellEditCommand.delete);
    public static readonly selectAll = StandardMenuWork.editing(
        StandardMenuAction.selectAll,
        ShellEditCommand.selectAll,
    );

    public static readonly toggleFullScreen = new StandardMenuWork(StandardMenuAction.toggleFullScreen, (target) =>
        target.window.toggleFullScreen(),
    );

    public static readonly minimize = new StandardMenuWork(StandardMenuAction.minimize, (target) =>
        target.window.minimize(),
    );

    public static readonly zoom = new StandardMenuWork(StandardMenuAction.zoom, (target) => target.window.zoom());

    public static readonly bringAllToFront = new StandardMenuWork(StandardMenuAction.bringAllToFront, (target) =>
        target.window.bringAllToFront(),
    );

    public static readonly quit = new StandardMenuWork(StandardMenuAction.quit, (target) => target.window.quit());

    public static readonly all: readonly StandardMenuWork[] = [
        StandardMenuWork.undo,
        StandardMenuWork.redo,
        StandardMenuWork.cut,
        StandardMenuWork.copy,
        StandardMenuWork.paste,
        StandardMenuWork.pasteAndMatchStyle,
        StandardMenuWork.delete,
        StandardMenuWork.selectAll,
        StandardMenuWork.toggleFullScreen,
        StandardMenuWork.minimize,
        StandardMenuWork.zoom,
        StandardMenuWork.bringAllToFront,
        StandardMenuWork.quit,
    ];

    // #endregion

    // #region Variables

    /** The core's row this does the work of. */
    private readonly action: StandardMenuAction;

    private readonly work: (target: StandardMenuTarget) => void;

    // #endregion

    // #region Constructors

    private constructor(action: StandardMenuAction, work: (target: StandardMenuTarget) => void) {
        this.action = action;
        this.work = work;
    }

    // #endregion

    // #region Actions - Performing

    /** The work of the core's row `action`, or none for a row this window doesn't know. */
    public static of(action: StandardMenuAction): StandardMenuWork | undefined {
        return StandardMenuWork.all.find((work) => work.action === action);
    }

    /** Does the row's work in the window `target` names. */
    public perform(target: StandardMenuTarget): void {
        this.work(target);
    }

    private static editing(action: StandardMenuAction, command: ShellEditCommand): StandardMenuWork {
        return new StandardMenuWork(action, (target) => target.editing.run(command));
    }

    // #endregion
}
