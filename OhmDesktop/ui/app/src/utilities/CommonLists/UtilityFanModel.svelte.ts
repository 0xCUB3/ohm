import { untrack } from "svelte";

import {
    type BrandColor,
    DesignLayout,
    DesignMotion,
    type SpaceTextTone,
    UtilityLabel,
    UtilitySurface,
} from "@ohm/contracts";
import { entranceScale, motion as tokens } from "@ohm/design";

import { SpringAnimation } from "../../animation/SpringAnimation";
import { Timed } from "../../animation/Timed";
import { BrandColorStyle } from "../../appearance/BrandColorStyle";
import { KeyboardKey } from "../../core/KeyboardKey";
import type { UtilityPresentation } from "../UtilityPresentation.svelte";

// #region Types

interface FanGeometry {
    readonly origin: { readonly x: number; readonly y: number };
    readonly x: number;
    readonly y: number;
}

// #endregion

/**
 * The sidebar's utility fan, matching the Mac's `BrowserUtilityFanControl` and
 * `BrowserUtilityFanDestinationButton`: where each list's button stands beside
 * the Common Lists button and how it comes and goes, and how each says which
 * list is open and how many downloads there are.
 */
export class UtilityFanModel {
    // #region Static Variables

    private static readonly dismissal = Timed.of(tokens.dismissal);

    // #endregion

    // #region Variables

    private readonly presentation: UtilityPresentation;
    private geometry = $state.raw<FanGeometry | null>(null);

    public get isExpanded(): boolean {
        return this.presentation.isExpanded;
    }

    public readonly surfaces = UtilitySurface.all;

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

    public constructor(presentation: UtilityPresentation) {
        this.presentation = presentation;
        $effect(() => this.trackGeometry());
    }

    // #endregion

    // #region Actions - Layout

    public isSelected(surface: UtilitySurface): boolean {
        return this.presentation.surface === surface;
    }

    public backgroundStyle(surface: UtilitySurface): string | undefined {
        return this.isSelected(surface) ? BrandColorStyle.css(this.presentation.badgeColor) : undefined;
    }

    /** Staggers the first reveal, then retargets an interrupted destination from its live pose. */
    public attach(element: HTMLButtonElement, index: number): void {
        element.inert = true;
        const travel = new SpringAnimation(element);
        let last: readonly number[] | undefined;
        $effect(() => {
            const geometry = this.geometry;
            const shown = this.isExpanded && geometry !== null;
            const reduced = Timed.reducesMotion();
            if (!geometry) return;
            const half = DesignLayout.utilityFanButton.points / 2;
            const origin = [geometry.origin.x - half, geometry.origin.y - half, entranceScale, 0];
            const slot = index - (this.surfaces.length - 1) / 2;
            const destination = [
                geometry.x - half,
                geometry.y - half + slot * DesignLayout.utilityFanSpace.points,
                1,
                1,
            ];
            const target = shown ? destination : origin;
            const play = (): void => {
                const current = travel.sample();
                const from = current?.pose ?? last ?? origin;
                const resting = UtilityFanModel.draw(target);
                element.style.transform = resting.transform;
                element.style.opacity = String(resting.opacity);
                element.inert = !shown;
                last = target;
                if (reduced) {
                    travel.cancel();
                    return;
                }
                if (shown) {
                    travel.play(tokens.utilityFanReveal, from, target, UtilityFanModel.draw, current?.velocity);
                    return;
                }
                travel.playTimed(UtilityFanModel.dismissal, from, target, UtilityFanModel.draw, current?.velocity);
            };

            const delay =
                shown && !reduced && !travel.sample() && (!last || last[3] === 0)
                    ? index * DesignMotion.utilityFanStaggerMilliseconds
                    : 0;
            if (!delay) {
                play();
                return;
            }
            const timer = setTimeout(play, delay);
            return () => clearTimeout(timer);
        });
        $effect(() => () => travel.cancel());
    }

    private static draw([x, y, scale, alpha]: readonly number[]): { transform: string; opacity: number } {
        return { transform: `translate(${x}px, ${y}px) scale(${scale})`, opacity: alpha };
    }

    public symbolFor(surface: UtilitySurface): string {
        if (surface !== UtilitySurface.downloads) return surface.symbol;
        return this.presentation.badge?.fanSymbol ?? surface.symbol;
    }

    public strokeWidthFor(surface: UtilitySurface): number {
        return this.isSelected(surface) ? 2.25 : 1.75;
    }

    public ariaDescriptionFor(surface: UtilitySurface): string {
        if (this.isSelected(surface)) return UtilityLabel.selected.text;
        if (surface === UtilitySurface.downloads) {
            return this.presentation.badge?.downloadsCountLabel ?? UtilityLabel.notSelected.text;
        }
        return UtilityLabel.notSelected.text;
    }

    public showsBadgeFor(surface: UtilitySurface): boolean {
        return surface === UtilitySurface.downloads && (this.presentation.badge?.newCount ?? 0) > 0;
    }

    /** Escape from a focused fan destination closes its list and returns to the lists control. */
    public dismissFromKey(event: KeyboardEvent): void {
        if (event.defaultPrevented || !KeyboardKey.escape.matches(event)) return;
        event.preventDefault();
        event.stopPropagation();
        this.presentation.dismiss();
        this.presentation.triggerButton?.focus({ preventScroll: true });
    }

    private trackGeometry(): (() => void) | undefined {
        const open = this.presentation.isExpanded;
        const trigger = this.presentation.triggerButton;
        if (!open) return undefined;
        // Measured from the button's centre and its own width, which its press scale leaves alone, since a
        // list opens once the core has answered for it, while the button may still be springing back.
        const measure = (): void => {
            const button = trigger?.getBoundingClientRect();
            if (!trigger || !button) return;
            const centre = {
                x: Math.round(button.left + button.width / 2),
                y: Math.round(button.top + button.height / 2),
            };
            const half = DesignLayout.utilityFanButton.points / 2;
            const distance = trigger.offsetWidth / 2 + DesignLayout.utilityFanOffset.points + half;
            const x = centre.x + (trigger.closest(".sidebar-right") ? -distance : distance);
            const y = window.innerHeight / 2;
            const current = this.geometry;
            if (current?.origin.x === centre.x && current.origin.y === centre.y && current.x === x && current.y === y)
                return;
            this.geometry = { origin: centre, x, y };
        };
        untrack(measure);
        const observer = new ResizeObserver(measure);
        if (trigger) observer.observe(trigger);
        window.addEventListener("resize", measure);
        return () => {
            observer.disconnect();
            window.removeEventListener("resize", measure);
        };
    }

    // #endregion
}
