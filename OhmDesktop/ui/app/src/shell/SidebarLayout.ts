import { DesignLayout } from "@ohm/contracts";

/**
 * Sidebar geometry and layout calculations, matching the Mac's
 * `BrowserChromeLayout`, `TabFaviconMetrics`, `BrowserFolderLayout`, and
 * `BrowserPinnedTabReorderLayout`.
 */
export class SidebarLayout {
    // #region Static Variables

    /**
     * How wide the sidebar may be and the width a window opens with when it
     * keeps none of its own, as the Mac's `BrowserChromeLayout` sets them.
     */
    public static readonly widths = { minimum: 164, ideal: 289, maximum: 380 } as const;

    /** A row's favicon box, as the Mac's `TabFaviconMetrics.defaultSize`. */
    public static readonly rowIconSize = DesignLayout.sidebarFaviconSize;

    private static readonly rowSurfaceInsetPerLevel = 4;
    private static readonly rowContentIndentPerLevel = 12;
    private static readonly splitContentIndentPerLevel = 16;
    private static readonly minimumTileWidth = 24;
    private static readonly baseTileWidth = 36;
    private static readonly baseColumns = 4;
    private static readonly maximumAutoColumns = 6;

    // #endregion

    // #region Actions - Layout

    /** Clamps `width` to the sidebar's allowed minimum and maximum bounds. */
    public static clampWidth(width: number): number {
        return Math.min(Math.max(width, SidebarLayout.widths.minimum), SidebarLayout.widths.maximum);
    }

    /**
     * Where a row stands inside the folders and splits that hold it, as the
     * Mac's `BrowserFolderLayout` places it: each level in insets the row's
     * surface 4px on both sides and its content 12px more, so its icon moves in
     * 16px a level. A split's members sit on the split's own card, which insets
     * them already, and their content goes in 16px per level past the header.
     */
    public static rowPlacement(depth: number, inSplit: boolean): Record<string, string> {
        const level = Math.max(0, depth);
        if (inSplit) {
            return {
                "--row-inset": "0px",
                "--row-indent": `${SidebarLayout.splitContentIndentPerLevel * level}px`,
                "--row-depth": String(level),
            };
        }
        return {
            "--row-inset": `${SidebarLayout.rowSurfaceInsetPerLevel * level}px`,
            "--row-indent": `${SidebarLayout.rowContentIndentPerLevel * level}px`,
            "--row-depth": String(level),
        };
    }

    /**
     * Places a folder's surface, which stands where a row at its `depth`
     * does: inset from the sidebar's edges as that row is, and rounded as
     * its corners are (BrowserFolderHighlightSurface).
     */
    public static sectionPlacement(depth: number): Record<string, string> {
        const level = Math.max(0, depth);
        return {
            "--section-inset": `${SidebarLayout.rowSurfaceInsetPerLevel * level}px`,
            "--section-depth": String(level),
        };
    }

    /**
     * Computes balanced pinned-tile columns for the available `width`, matching
     * the Mac's `BrowserPinnedTabReorderLayout`.
     */
    public static pinColumns(count: number, width: number, scale: number, spacing: number, preferred: number): number {
        const minimumWidth = Math.max(SidebarLayout.minimumTileWidth, SidebarLayout.baseTileWidth * scale);
        const fitting = Math.max(1, Math.floor((width + spacing) / (minimumWidth + spacing)));
        const capacity = Math.min(
            fitting,
            preferred || Math.min(SidebarLayout.maximumAutoColumns, Math.round(SidebarLayout.baseColumns / scale)),
        );
        const tiles = Math.max(1, count);
        if (preferred) return Math.min(tiles, capacity);
        return Math.ceil(tiles / Math.ceil(tiles / capacity));
    }

    // #endregion
}
