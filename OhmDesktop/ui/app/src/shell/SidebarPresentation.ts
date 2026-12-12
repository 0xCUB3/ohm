/** Where the window lays out its sidebar, as the Mac's BrowserSidebarPresentation. */
export class SidebarPresentation {
    // #region Static Variables

    /** The sidebar sits beside the page and reserves width for it. */
    public static readonly docked = new SidebarPresentation("docked", true, false);

    /** The sidebar overlaps the page in a card. */
    public static readonly floating = new SidebarPresentation("floating", false, true);

    /** The sidebar remains off the leading edge with its reveal strip exposed. */
    public static readonly collapsed = new SidebarPresentation("collapsed", false, false);

    /** The places a sidebar can take. */
    public static readonly all = [
        SidebarPresentation.docked,
        SidebarPresentation.floating,
        SidebarPresentation.collapsed,
    ] as const;

    // #endregion

    // #region Variables

    /** The presentation's CSS class. */
    public readonly name: string;

    /** Whether this presentation reserves the sidebar's column. */
    public readonly isDocked: boolean;

    /** Whether this presentation lays the card over the page. */
    public readonly isFloating: boolean;

    /** Whether the sidebar is hidden beyond the edge. */
    public get isCollapsed(): boolean {
        return !this.isDocked && !this.isFloating;
    }

    // #endregion

    // #region Constructors

    private constructor(name: string, isDocked: boolean, isFloating: boolean) {
        this.name = name;
        this.isDocked = isDocked;
        this.isFloating = isFloating;
    }

    // #endregion

    // #region Actions - Layout

    /** Finds a presentation by its CSS name. */
    public static named(name: string): SidebarPresentation | undefined {
        return SidebarPresentation.all.find((presentation) => presentation.name === name);
    }

    /** Centers the resize handle over the dock gap or along the card's edge. */
    public resizeCenter(width: number, cardInset: number): string {
        return this.isDocked ? `calc(${width}px + var(--sidebar-gap) / 2)` : `${cardInset + width}px`;
    }

    // #endregion
}
