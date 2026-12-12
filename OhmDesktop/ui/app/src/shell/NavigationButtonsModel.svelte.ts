import { NavigationHistoryMenu, type PageState, SidebarChromeLabel } from "@ohm/contracts";

import type { Browsing } from "../core/Browsing";
import type { CoreMenuPresenter } from "./ContextMenu/CoreMenuPresenter";
import type { NavigationHistoryControl } from "./NavigationHistoryControl";

// #region Types

/** What the window lends its navigation buttons, read as it stands now. */
export interface NavigationButtonsSource {
    readonly browsing: Browsing;
    readonly menus: CoreMenuPresenter;
    readonly windowId: string;
    readonly page: PageState | null;
}

// #endregion

/**
 * Back, Forward, and Reload or Stop for the page the window shows. A right
 * click on Back or Forward, or a press held on it, lists that direction of the
 * page's history from the core's `NavigationHistoryMenu`, as the Mac's
 * `BrowserNavigationHistoryMenuTriggerView` does.
 */
export class NavigationButtonsModel {
    // #region Static Variables

    /** How long a press rests on Back or Forward before its history opens. */
    private static readonly holdDelay = 400;

    /** How far the pointer may wander before a held press stops counting. */
    private static readonly holdTolerance = 6;

    // #endregion

    // #region Variables

    private readonly source: NavigationButtonsSource;
    public readonly toolbarLabel = SidebarChromeLabel.navigation.text;
    private holdTimer: ReturnType<typeof setTimeout> | null = null;
    private holdOrigin: { readonly x: number; readonly y: number } | null = null;

    /** The control whose held press opened its menu, so the click that ends the press does not step. */
    private heldOpen: NavigationHistoryControl | null = null;

    /** Whether the page is loading, so the third button stops it. */
    public get isLoading(): boolean {
        return this.source.page?.live.isLoading ?? false;
    }

    /** Whether there is a page to reload or stop. */
    public get hasPage(): boolean {
        return this.source.page !== null;
    }

    public get reloadLabel(): string {
        return this.isLoading ? "Stop" : "Reload";
    }

    // #endregion

    // #region Constructors

    /** Follows `source`, dropping a press still being held when the buttons go away. */
    public constructor(source: NavigationButtonsSource) {
        this.source = source;
        $effect(() => {
            void this.source.page?.id;
            return () => this.releaseHold();
        });
    }

    // #endregion

    // #region Actions - Navigation

    /** Whether `control` can step the page now. */
    public isAvailable(control: NavigationHistoryControl): boolean {
        return control.isAvailable(this.source.page);
    }

    /** Steps the page in `control`'s direction, unless a held press just opened its menu. */
    public navigate(control: NavigationHistoryControl, event: MouseEvent): void {
        const page = this.source.page;
        const held = event.detail > 0 && this.heldOpen === control;
        this.heldOpen = null;
        if (held || !page) return;
        control.navigate(this.source.browsing, page);
    }

    /** Stops the page loading, or loads it again. */
    public reloadOrStop(): void {
        const page = this.source.page;
        if (!page) return;
        void (page.live.isLoading ? this.source.browsing.stop(page.id) : this.source.browsing.reload(page.id));
    }

    // #endregion

    // #region Actions - History Menu

    /** Opens `control`'s history at the pointer, for a right click. */
    public openMenu(control: NavigationHistoryControl, event: MouseEvent): void {
        this.releaseHold();
        const question = this.question(control);
        if (question) this.source.menus.openAt(event, question);
    }

    /** Starts timing a primary press on `control`, which opens its history below it once held. */
    public press(control: NavigationHistoryControl, event: PointerEvent & { currentTarget: HTMLElement }): void {
        this.heldOpen = null;
        const page = this.source.page;
        if (!event.isPrimary || event.button !== 0 || !page || !control.isAvailable(page)) return;
        this.releaseHold();
        const anchor = event.currentTarget;
        this.holdOrigin = { x: event.clientX, y: event.clientY };
        this.holdTimer = setTimeout(() => this.holdElapsed(control, anchor, page.id), NavigationButtonsModel.holdDelay);
    }

    /** Lets a held press go when the pointer wanders off its start. */
    public pointerMoved(event: PointerEvent): void {
        const origin = this.holdOrigin;
        if (!origin) return;
        if (Math.hypot(event.clientX - origin.x, event.clientY - origin.y) > NavigationButtonsModel.holdTolerance)
            this.releaseHold();
    }

    /** Ends a press before it was held long enough. */
    public releaseHold(): void {
        if (this.holdTimer !== null) clearTimeout(this.holdTimer);
        this.holdTimer = null;
        this.holdOrigin = null;
    }

    private holdElapsed(control: NavigationHistoryControl, anchor: HTMLElement, pageId: string): void {
        this.releaseHold();
        if (this.source.page?.id !== pageId) return;
        const question = this.question(control);
        if (!question) return;
        this.heldOpen = control;
        const source = this.source;
        this.source.menus.openBelow(anchor, question, 4, {
            get isCurrent() {
                return anchor.isConnected && source.page?.id === pageId;
            },
        });
    }

    private question(control: NavigationHistoryControl): NavigationHistoryMenu | null {
        const page = this.source.page;
        if (!page) return null;
        return NavigationHistoryMenu({ windowId: this.source.windowId, pageId: page.id, direction: control.direction });
    }

    // #endregion
}
