import type { DeviceAppearance, FolderState, TabState } from "@ohm/contracts";

import type { PreviewSubjectReading, PreviewSubjectSource } from "./PreviewSubject";

/** Looks up a tab and reads whether its preview is enabled. */
export class TabPreviewSubject implements PreviewSubjectReading {
    // #region Actions - Subject

    /** Reads the device's tab hover-preview preference. */
    public allowed(appearance: DeviceAppearance | undefined): boolean {
        return appearance?.previewsTabsOnHover ?? true;
    }

    /** Finds the tab in the current sidebar. */
    public tab(id: string, source: PreviewSubjectSource): TabState | undefined {
        return source.tabs.get(id);
    }

    /** A tab subject has no folder. */
    public folder(): FolderState | undefined {
        return undefined;
    }

    // #endregion
}
