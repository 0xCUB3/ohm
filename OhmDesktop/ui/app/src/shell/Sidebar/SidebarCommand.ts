import type { ShortcutCommand } from "@ohm/contracts";

// #region Types

/** The Windows key code and modifiers for a sidebar keystroke. */
export interface SidebarKeyStroke {
    readonly code: number;
    readonly control: boolean;
    readonly shift: boolean;
    readonly alt: boolean;
}

// #endregion

/** Lets each attached sidebar take a window command while its selection owns the keys. */
export class SidebarCommand extends Event {
    // #region Static Variables

    /** The DOM event the containing window sends to its mounted sidebars. */
    public static readonly eventName = "ohm-sidebar-command";

    // #endregion

    // #region Variables

    /** The command the window is about to run. */
    public readonly command: ShortcutCommand;

    /** The command's chord on this device, if bound. */
    public readonly keys: SidebarKeyStroke | null;

    // #endregion

    // #region Constructors

    /** Creates an event a sidebar can cancel to take the command. */
    public constructor(command: ShortcutCommand, keys: SidebarKeyStroke | null) {
        super(SidebarCommand.eventName, { cancelable: true });
        this.command = command;
        this.keys = keys;
    }

    // #endregion
}
