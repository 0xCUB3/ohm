import type { ShellSidePanel } from "@ohm/core-client";

import type { WindowExtensionPanels } from "./WindowExtensionPanels.svelte";

/** Holds the action's icon for as long as the panel header shows it. */
export class ExtensionSidePanelArtwork {
    // #region Variables

    public url = $state<string | null>(null);

    // #endregion

    // #region Constructors

    public constructor(panels: WindowExtensionPanels, panel: ShellSidePanel) {
        $effect(() => {
            let active = true;
            void panels
                .icon(panel)
                .then((bytes) => {
                    if (active && bytes?.length) this.url = URL.createObjectURL(new Blob([bytes as BlobPart]));
                })
                .catch(() => undefined);
            return () => {
                active = false;
                if (this.url) URL.revokeObjectURL(this.url);
            };
        });
    }

    // #endregion
}
