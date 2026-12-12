import type { DeviceAppearance, FolderState, TabState } from "@ohm/contracts";

import type { PreviewSubjectReading, PreviewSubjectSource } from "./PreviewSubject";

/** Looks up a folder and reads whether its preview is enabled. */
export class FolderPreviewSubject implements PreviewSubjectReading {
    // #region Actions - Subject

    /** Reads the device's folder hover-preview preference. */
    public allowed(appearance: DeviceAppearance | undefined): boolean {
        return appearance?.previewsFoldersOnHover ?? true;
    }

    /** A folder subject has no tab of its own. */
    public tab(): TabState | undefined {
        return undefined;
    }

    /** Finds the folder in the current sidebar. */
    public folder(id: string, source: PreviewSubjectSource): FolderState | undefined {
        return source.space.folders.find((folder) => folder.id === id);
    }

    // #endregion
}
