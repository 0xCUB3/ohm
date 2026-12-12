import { Tween } from "svelte/motion";

import { type BrandColor, DesignLayout, type SpaceTextTone, UtilityLabel, type UtilitySurface } from "@ohm/contracts";
import { entranceScale, motion as tokens } from "@ohm/design";

import { PoseAnimation } from "../../animation/PoseAnimation";
import { Timed } from "../../animation/Timed";
import { BrandColorStyle } from "../../appearance/BrandColorStyle";
import { KeyboardKey } from "../../core/KeyboardKey";
import type { CoreMenuPresenter } from "../../shell/ContextMenu/CoreMenuPresenter";
import type { UtilityPresentation } from "../UtilityPresentation.svelte";

/**
 * The sidebar's Common Lists button, matching the Mac's
 * `BrowserSpaceSwitcherCommonListsButton`: it wears the symbol of the list a
 * press opens, springs as it is pressed, bounces as a download arrives, says
 * whether the lists are open and how many downloads finished unseen, and
 * offers the list it opens in its menu.
 */
export class CommonListsButtonModel {
    // #region Static Variables

    private static readonly mousePointerType = "mouse";
    private static readonly pressedScale = 0.9;
    private static readonly restingScale = 1;

    // #endregion

    // #region Variables

    private readonly presentation: UtilityPresentation;
    private readonly menus: CoreMenuPresenter;
    private readonly pressed: Tween<number>;

    public get isExpanded(): boolean {
        return this.presentation.isExpanded;
    }

    public get openedSurface(): UtilitySurface {
        return this.presentation.openedSurface;
    }

    public get tooltip(): string {
        return UtilityLabel.commonListsTooltip.text;
    }

    /** Whether the lists are open, and how many downloads finished unseen while there are any. */
    public get ariaDescription(): string {
        const badge = this.presentation.badge;
        if (this.presentation.isExpanded) return badge?.expandedAccessibilityValue ?? UtilityLabel.expanded.text;
        return badge?.collapsedAccessibilityValue ?? UtilityLabel.collapsed.text;
    }

    public get showsProgress(): boolean {
        return this.presentation.badge?.isTransferring ?? false;
    }

    public get progressInk(): string {
        return BrandColorStyle.css(this.badgeColor);
    }

    public readonly progressDiameter = DesignLayout.sidebarPointerTarget;

    public get symbolStrokeWidth(): number {
        return this.presentation.isExpanded ? 2.25 : 1.75;
    }

    public get transformStyle(): string | undefined {
        return this.pressed.current === CommonListsButtonModel.restingScale
            ? undefined
            : `scale(${this.pressed.current})`;
    }

    public get showsBadge(): boolean {
        return (this.presentation.badge?.newCount ?? 0) > 0;
    }

    public get badgeCount(): number {
        return this.presentation.badge?.displayedCount ?? 0;
    }

    public get badgeUsesDangerTint(): boolean {
        return this.presentation.badge?.usesDangerTint ?? false;
    }

    public get badgeProgress(): number | null {
        return this.presentation.badge?.progress ?? null;
    }

    public get badgeColor(): BrandColor {
        return this.presentation.badgeColor;
    }

    public get badgeTone(): SpaceTextTone {
        return this.presentation.badgeTone;
    }

    // #endregion

    // #region Constructors

    public constructor(presentation: UtilityPresentation, menus: CoreMenuPresenter) {
        this.presentation = presentation;
        this.menus = menus;
        const press = Timed.of(tokens.press);
        this.pressed = new Tween(CommonListsButtonModel.restingScale, {
            duration: press.duration,
            easing: press.easing,
        });
    }

    // #endregion

    // #region Actions - Input

    public handlePointerDown(event: PointerEvent): void {
        const primary =
            event.pointerType === CommonListsButtonModel.mousePointerType
                ? event.button <= 0
                : event.isPrimary !== false;
        if (!primary) return;
        this.pressed.target = CommonListsButtonModel.pressedScale;
        const release = (): void => {
            this.pressed.target = CommonListsButtonModel.restingScale;
            removeEventListener("pointerup", release);
            removeEventListener("pointercancel", release);
        };
        addEventListener("pointerup", release);
        addEventListener("pointercancel", release);
    }

    public handleKeyDown(event: KeyboardEvent): void {
        if (KeyboardKey.enter.matches(event) && !event.repeat) {
            this.pressed.target = CommonListsButtonModel.pressedScale;
        }
    }

    public handleKeyUp(event: KeyboardEvent): void {
        if (KeyboardKey.enter.matches(event)) {
            this.pressed.target = CommonListsButtonModel.restingScale;
        }
    }

    public handleBlur(): void {
        this.pressed.target = CommonListsButtonModel.restingScale;
    }

    /** Offers the lists the button can open, from the core (`UtilitySurfaceMenu`), in place of the system's menu. */
    public handleContextMenu(event: MouseEvent): void {
        event.preventDefault();
        const question = this.presentation.surfaceMenu();
        if (question) this.menus.openAt(event, question);
    }

    /** Approximates the Mac's system symbol bounce when the document reaches this control. */
    public attachBounce(node: HTMLElement): void {
        let last: number | undefined;
        $effect(() => {
            const count = this.presentation.downloadArrival;
            const changed = last !== undefined && count !== last;
            last = count;
            if (!changed) return;
            if (Timed.reducesMotion()) return;
            const animation = PoseAnimation.play(node, { scale: entranceScale }, { scale: 1 }, tokens.contentState);
            return () => animation.cancel();
        });
    }

    // #endregion
}
