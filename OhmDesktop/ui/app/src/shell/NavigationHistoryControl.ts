import { type Change, HistoryMenuDirection, type PageState } from "@ohm/contracts";

import type { Browsing } from "../core/Browsing";

/**
 * One direction of page history beside the address: its chevron, whether it
 * can act now, the step it takes, and the direction of the core's history
 * menu behind it, as the Mac's `BrowserSidebarNavigationControl`.
 */
export class NavigationHistoryControl {
    // #region Static Variables

    public static readonly back = new NavigationHistoryControl(
        HistoryMenuDirection.back,
        "chevron.left",
        "Back",
        (page) => page.live.canGoBack,
        (browsing, pageId) => browsing.back(pageId),
    );

    public static readonly forward = new NavigationHistoryControl(
        HistoryMenuDirection.forward,
        "chevron.right",
        "Forward",
        (page) => page.live.canGoForward,
        (browsing, pageId) => browsing.forward(pageId),
    );

    /** The controls in the order the window draws them. */
    public static readonly all: readonly NavigationHistoryControl[] = [
        NavigationHistoryControl.back,
        NavigationHistoryControl.forward,
    ];

    // #endregion

    // #region Variables

    /** The direction the core's `NavigationHistoryMenu` lists for this control. */
    public readonly direction: HistoryMenuDirection;
    public readonly symbol: string;
    public readonly label: string;
    private readonly steps: (page: PageState) => boolean;
    private readonly step: (browsing: Browsing, pageId: string) => Promise<readonly Change[]>;

    // #endregion

    // #region Constructors

    private constructor(
        direction: HistoryMenuDirection,
        symbol: string,
        label: string,
        steps: (page: PageState) => boolean,
        step: (browsing: Browsing, pageId: string) => Promise<readonly Change[]>,
    ) {
        this.direction = direction;
        this.symbol = symbol;
        this.label = label;
        this.steps = steps;
        this.step = step;
    }

    // #endregion

    // #region Actions - Navigation

    /** The direction carried by the engine's signed history swipe progress. */
    public static forSwipe(progress: number): NavigationHistoryControl {
        return progress < 0 ? NavigationHistoryControl.back : NavigationHistoryControl.forward;
    }

    /** Whether `page` has an entry in this direction to step to. */
    public isAvailable(page: PageState | null): boolean {
        return page !== null && this.steps(page);
    }

    /** Steps `page` one entry in this direction. */
    public navigate(browsing: Browsing, page: PageState): void {
        void this.step(browsing, page.id);
    }

    // #endregion
}
