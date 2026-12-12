import { SoftwareUpdates } from "../updates/SoftwareUpdates.svelte";
import type { SettingsRowFootnote } from "./SettingsControlView";

/**
 * The note under About's Software updates group, as the Mac's
 * BrowserSoftwareUpdateSettingsSection shows its channel guidance, or why an
 * uninstalled copy cannot update.
 */
export class SoftwareUpdatesFootnote implements SettingsRowFootnote {
    // #region Variables

    public get text(): string | null {
        return SoftwareUpdates.shared.guidance;
    }

    // #endregion
}
