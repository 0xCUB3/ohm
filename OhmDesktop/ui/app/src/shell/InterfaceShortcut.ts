import { ShortcutModifiers, ShortcutSpecialKey } from "@ohm/contracts";
import type { ShellShortcut } from "@ohm/core-client";

import { ShortcutKeys } from "../core/ShortcutKeys";
import { SpecialKey } from "../core/SpecialKey";
import type { WindowCommands } from "./WindowCommands";

/**
 * The few keys a window answers itself rather than through one of the core's
 * commands: Ctrl+, opens Settings, as Windows' apps open theirs, and a page
 * that uses the keys keeps them; Esc closes a Peek, which the window holds
 * while one shows, before the Peek's page or any other has it; and Alt
 * pressed and let go on its own, which the shell hears itself and names
 * `showAppMenu`, opens the window's application menu, as Windows apps do.
 */
export class InterfaceShortcut {
    // #region Static Variables

    public static readonly openSettings = new InterfaceShortcut(
        "openSettings",
        new ShortcutKeys({ key: ",", isSpecialKey: false, modifiers: ShortcutModifiers.Command }),
        false,
        (commands) => commands.openSettings(),
    );

    public static readonly closePeek = new InterfaceShortcut(
        "closePeek",
        new ShortcutKeys({ key: SpecialKey.escape.key.name, isSpecialKey: true, modifiers: 0 }),
        true,
        (commands) => commands.closePeek(),
    );

    public static readonly showAppMenu = new InterfaceShortcut("showAppMenu", null, false, (commands) =>
        commands.showAppMenu(),
    );

    public static readonly focusNextRegion = new InterfaceShortcut(
        "focusNextRegion",
        new ShortcutKeys({ key: ShortcutSpecialKey.f6.name, isSpecialKey: true, modifiers: 0 }),
        true,
        (commands) => commands.context.focusRegion(false),
    );

    public static readonly focusPreviousRegion = new InterfaceShortcut(
        "focusPreviousRegion",
        new ShortcutKeys({ key: ShortcutSpecialKey.f6.name, isSpecialKey: true, modifiers: ShortcutModifiers.Shift }),
        true,
        (commands) => commands.context.focusRegion(true),
    );

    public static readonly all: readonly InterfaceShortcut[] = [
        InterfaceShortcut.openSettings,
        InterfaceShortcut.closePeek,
        InterfaceShortcut.showAppMenu,
        InterfaceShortcut.focusNextRegion,
        InterfaceShortcut.focusPreviousRegion,
    ];

    // #endregion

    // #region Variables

    /** The name the shell reports when the keys are pressed. */
    public readonly name: string;

    /** The keys as the shell binds them, none or one: the shell hears Alt on its own itself. */
    public readonly bindings: readonly ShellShortcut[];

    private readonly perform: (commands: WindowCommands) => void;

    // #endregion

    // #region Constructors

    private constructor(
        name: string,
        keys: ShortcutKeys | null,
        beforePage: boolean,
        perform: (commands: WindowCommands) => void,
    ) {
        this.name = name;
        this.bindings = keys
            ? [
                  {
                      command: name,
                      key: keys.code ?? 0,
                      control: keys.control,
                      shift: keys.shift,
                      alt: keys.alt,
                      beforePage,
                      secondPress: false,
                      yieldsToText: false,
                  },
              ]
            : [];
        this.perform = perform;
    }

    // #endregion

    // #region Actions - Running

    /** The interface's own shortcut the shell names `name`, if it is one. */
    public static named(name: string): InterfaceShortcut | undefined {
        return InterfaceShortcut.all.find((candidate) => candidate.name === name);
    }

    /** Does what the keys do in the window `commands` runs. */
    public run(commands: WindowCommands): void {
        this.perform(commands);
    }

    // #endregion
}
