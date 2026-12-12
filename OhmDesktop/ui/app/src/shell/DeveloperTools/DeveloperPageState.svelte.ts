import {
    CloseInspector,
    DeveloperViewportPreset,
    type DeveloperViewportSize,
    type InspectorPanel,
    OpenInspector,
} from "@ohm/contracts";

import type { Session } from "../../Session";

/** Presentation carried by one live page, as in BrowserPage on the Mac. */
export class DeveloperPageState {
    // #region Variables

    public override = $state<boolean | null>(null);
    public viewport = $state.raw<DeveloperViewportSize | null>(null);
    public preset = $state.raw(DeveloperViewportPreset.normal);
    public selectingRegion = $state(false);
    public inspectorPanel = $state<InspectorPanel | null>(null);
    public inspectorRevision = $state(0);
    private changingInspector = false;

    // #endregion

    // #region Actions - Inspecting

    /** Mirrors BrowserPage.toggleDeveloperPanel for this page's inspector. */
    public async inspect(core: Session["core"], pageId: string, panel: InspectorPanel | null): Promise<void> {
        if (this.changingInspector) return;
        this.changingInspector = true;
        try {
            if (panel !== null && panel === this.inspectorPanel) {
                if (await core.request(CloseInspector({ pageId }))) this.inspectorPanel = null;
                return;
            }
            if (await core.request(OpenInspector({ pageId, panel }))) this.inspectorPanel = panel;
        } catch {
            return;
        } finally {
            this.changingInspector = false;
        }
    }

    public inspectorClosed(): void {
        this.inspectorPanel = null;
        this.inspectorRevision++;
    }

    // #endregion
}
