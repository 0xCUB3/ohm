import type { ShellShortcut } from "@ohm/core-client";

import type { WindowShortcuts } from "../shell/WindowShortcuts.svelte";

/** Probes the window's real keyboard routing while keeping the commands' effects out of a capture. */
export class ShortcutSnapshotFixture {
    // #region Variables

    /** The mounted window whose shortcuts receive the synthetic key events. */
    private window?: WindowShortcuts;

    /** Whether a keyboard probe should record the command instead of running it. */
    private verifying = false;

    /** The command selected by the last synthetic key event. */
    private command?: string;

    // #endregion

    // #region Constructors

    /** Starts without a mounted window or a probe. */
    private constructor() {}

    // #endregion

    // #region Actions - Routing

    /** Opens the shortcut probe in the requested snapshot session. */
    public static install(): ShortcutSnapshotFixture {
        const fixture = new ShortcutSnapshotFixture();
        Object.assign(globalThis, { ohmShortcutSnapshotFixture: fixture });
        return fixture;
    }

    /** Connects the fixture to the window's shortcuts for their lifetime. */
    public attach(shortcuts: WindowShortcuts): () => void {
        this.window = shortcuts;
        return () => {
            if (this.window === shortcuts) this.window = undefined;
        };
    }

    /** Records a routed command while verification is in progress. */
    public record(command: string): boolean {
        if (!this.verifying) return false;
        this.command = command;
        return true;
    }

    /** Verifies each active binding from the focused source without running the command. */
    public verifyRouting(selector: string): void {
        const target = document.querySelector(selector);
        if (!target || target !== document.activeElement) throw new Error("The shortcut source does not have focus.");
        const bindings = this.window?.activeBindings;
        if (!bindings?.length) throw new Error("The window's shortcuts are missing.");
        const tested = new Set<string>();
        this.verifying = true;
        try {
            for (const binding of bindings) {
                const keys = [binding.key, binding.control, binding.shift, binding.alt].join();
                if (tested.has(keys)) continue;
                tested.add(keys);
                this.verifyBinding(binding, target);
            }
        } finally {
            this.verifying = false;
        }
    }

    /** Checks that the event is claimed and routed, or yielded to its text field. */
    private verifyBinding(binding: ShellShortcut, target: Element): void {
        this.command = undefined;
        const event = new KeyboardEvent("keydown", {
            keyCode: binding.key,
            ctrlKey: binding.control,
            shiftKey: binding.shift,
            altKey: binding.alt,
            bubbles: true,
            cancelable: true,
        });
        target.dispatchEvent(event);
        const yields = binding.yieldsToText && target instanceof HTMLInputElement;
        if (this.command !== (yields ? undefined : binding.command) || event.defaultPrevented === yields) {
            throw new Error("Unexpected shortcut dispatch for " + binding.command);
        }
    }

    // #endregion
}
