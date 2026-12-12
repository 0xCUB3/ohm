import { type UpdateCommand, type UpdateCommandVisitor, visitUpdateCommand } from "@ohm/contracts";

import type { SoftwareUpdates } from "./SoftwareUpdates.svelte";

/**
 * Performs what the software update settings offer, each of the core's
 * update commands on Windows' updater, as the Mac's
 * BrowserSidebarWidgetAction performs its buttons on the update model.
 */
export class UpdateCommands implements UpdateCommandVisitor<void> {
    // #region Variables

    private readonly updates: SoftwareUpdates;

    // #endregion

    // #region Constructors

    public constructor(updates: SoftwareUpdates) {
        this.updates = updates;
    }

    // #endregion

    // #region Actions - Commands

    /** Does what pressing `command`'s button asks. */
    public perform(command: UpdateCommand): void {
        visitUpdateCommand(command, this);
    }

    public check(): void {
        void this.updates.check();
    }

    public install(): void {
        void this.updates.install();
    }

    public dismiss(): void {
        this.updates.dismiss();
    }

    // #endregion
}
