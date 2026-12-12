import { untrack } from "svelte";

import { PerformCommand, ShortcutCommand } from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { WindowShortcuts } from "../shell/WindowShortcuts.svelte";
import type { QuickWindowModel } from "./QuickWindowModel.svelte";

/**
 * Runs a Quick Window's commands from their keys, as a browser window's
 * `WindowShortcuts` does: the shell offers the window the keys the core binds,
 * and each runs the core's command for the window's own page, which the core
 * performs there or asks the window to (`QuickWindowActionPerformer`).
 */
export class QuickWindowShortcuts {
    // #region Variables

    private readonly window: QuickWindowModel;
    private sent = "";

    // #endregion

    // #region Constructors

    /** Starts binding the window's keys; make it while the window's component initializes. */
    public constructor(window: QuickWindowModel) {
        this.window = window;
        $effect(() => untrack(() => this.install()));
        $effect(() => this.bind());
    }

    // #endregion

    // #region Actions - Binding

    private bind(): void {
        const bindings = this.window.session.state.shortcuts?.bindings ?? [];
        untrack(() => {
            const table = WindowShortcuts.commandBindings(bindings);
            const text = JSON.stringify(table);
            if (text === this.sent) return;
            this.sent = text;
            void this.window.shell.shortcuts(table);
        });
    }

    private install(): () => void {
        const shell = this.window.shell;
        shell.onShortcut = (name): void => this.run(name);
        shell.onPageZoomStep = (pageId, zoomIn): void => {
            this.window.zoom.step(pageId, zoomIn, () => this.window.forPage(pageId));
        };
        return (): void => {
            shell.onShortcut = undefined;
            shell.onPageZoomStep = undefined;
        };
    }

    // #endregion

    // #region Actions - Running

    private run(name: string): void {
        const command = ShortcutCommand.named(name);
        if (!command) return;
        this.window.recordActivity();
        void this.window.session.core
            .send(PerformCommand({ command, context: this.window.current() }))
            .catch((error: unknown) => {
                if (!(error instanceof CoreRejection)) throw error;
            });
    }

    // #endregion
}
