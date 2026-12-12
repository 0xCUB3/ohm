import type { BrandColor } from "@ohm/contracts";

/**
 * The folder and split-group colour palette, matching the Mac's BrowserFolderColorPalette.
 */
export class FolderColorPalette {
    // #region Static Variables

    /** The Mac's folderDefault (Slate), the colour a folder or split wears until one is chosen. */
    public static readonly folderDefault: BrandColor = { red: 0.43, green: 0.48, blue: 0.54, alpha: 1 };

    // #endregion
}
