import type { PageArea } from "@ohm/contracts";

import { SpecialKey } from "../../core/SpecialKey";
import type { DeveloperPageModel } from "./DeveloperPageModel.svelte";
import { DeveloperTools } from "./DeveloperTools";

// #region Types

interface SelectionPoint {
    readonly x: number;
    readonly y: number;
}

// #endregion

/** The pointer rectangle and focus for BrowserRegionCaptureOverlay. */
export class RegionSelection {
    // #region Static Variables

    public static readonly label = "Page capture selection";
    public static readonly instruction = "Drag to capture a portion of this page";
    private static readonly minimumLength = 12;

    // #endregion

    // #region Variables

    private readonly page: DeveloperPageModel;
    private origin: SelectionPoint | null = null;
    private pointer: number | null = null;
    public overlay = $state<HTMLElement>();
    public selection = $state.raw<PageArea | null>(null);

    // #endregion

    // #region Constructors

    public constructor(page: DeveloperPageModel) {
        this.page = page;
        $effect(() => this.focus());
    }

    // #endregion

    // #region Actions - Selecting

    public begin(event: PointerEvent): void {
        if (!this.overlay || event.button !== 0 || !event.isPrimary) return;
        this.origin = this.point(event, this.overlay);
        this.pointer = event.pointerId;
        this.overlay.setPointerCapture(event.pointerId);
        event.preventDefault();
    }

    public move(event: PointerEvent): void {
        if (!this.origin || !this.overlay || this.pointer !== event.pointerId) return;
        const end = this.point(event, this.overlay);
        const width = Math.abs(end.x - this.origin.x);
        const height = Math.abs(end.y - this.origin.y);
        this.selection =
            width >= RegionSelection.minimumLength && height >= RegionSelection.minimumLength
                ? { x: Math.min(end.x, this.origin.x), y: Math.min(end.y, this.origin.y), width, height }
                : null;
    }

    public finish(event: PointerEvent): void {
        if (this.pointer !== event.pointerId) return;
        this.move(event);
        const selection = this.selection;
        this.reset();
        if (!selection) return;
        this.page.state.selectingRegion = false;
        void DeveloperTools.of(this.page.session).captureRegion(this.page.pageId, selection);
    }

    public reset(): void {
        this.origin = null;
        this.pointer = null;
        this.selection = null;
    }

    public keyDown(event: KeyboardEvent): void {
        if (!SpecialKey.escape.matches(event)) return;
        event.preventDefault();
        event.stopPropagation();
        this.page.state.selectingRegion = false;
    }

    private point(event: PointerEvent, surface: HTMLElement): SelectionPoint {
        const rect = surface.getBoundingClientRect();
        if (!rect.width || !rect.height) return { x: 0, y: 0 };
        const x = Math.min(Math.max((event.clientX - rect.left) / rect.width, 0), 1);
        const y = Math.min(Math.max((event.clientY - rect.top) / rect.height, 0), 1);
        return { x: Math.round(x * surface.clientWidth), y: Math.round(y * surface.clientHeight) };
    }

    private focus(): (() => void) | undefined {
        const overlay = this.overlay;
        if (!overlay) return;
        const previous = document.activeElement;
        overlay.focus({ preventScroll: true });
        return () => {
            if (document.activeElement === overlay && previous instanceof HTMLElement && previous.isConnected)
                previous.focus({ preventScroll: true });
        };
    }

    // #endregion
}
