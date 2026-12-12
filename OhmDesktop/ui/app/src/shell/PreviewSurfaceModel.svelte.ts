import type { Snippet } from "svelte";
import { innerHeight, innerWidth } from "svelte/reactivity/window";

import { DesignLayout } from "@ohm/contracts";
import { entranceScale, motion, spacing } from "@ohm/design";

import type { Presence } from "../animation/Presence";
import { Timed } from "../animation/Timed";
import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import type { PreviewState } from "./PreviewState.svelte";

// #region Types

/** The preview and row geometry a card rests against. */
export interface PreviewSurfaceProps {
    readonly appearance: WindowAppearance;
    readonly state: PreviewState;
    readonly row: DOMRect;
    readonly edge: number;
    readonly parent?: PreviewState;
    readonly children: Snippet;
}

// #endregion

/** Places a preview beside its row and grows it from that edge, as BrowserTabPreviewCardSlot does. */
export class PreviewSurfaceModel {
    // #region Static Variables

    private static readonly rise = 6;
    private static readonly estimatedHeight = 220;

    // #endregion

    // #region Variables

    private readonly slot: PreviewSurfaceProps;

    /** The preview element the pointer aims toward. */
    public element: HTMLDivElement | undefined;

    /** The measured height once the preview is laid out. */
    public height: number;

    /** The width of the card before applying its window cap. */
    public readonly preferredWidth = DesignLayout.tabPreviewWidth.points;

    /** The horizontal window coordinate of the preview's near edge. */
    public readonly left: number;

    /** The vertical window coordinate of the preview's top edge. */
    public readonly top: number;

    /** The point nearest the center of the row, in the preview's coordinates. */
    public readonly origin: string;

    private readonly width: number;
    private readonly opensTrailing: boolean;

    /** The entrance pose and timing when the preview appears. */
    public get entrance(): Parameters<typeof Presence.transition>[1] {
        return {
            pose: { opacity: 0, scale: entranceScale },
            timing: Timed.reducesMotion() ? motion.hover : motion.tabPreview,
        };
    }

    /** The exit pose and timing when the preview goes away. */
    public get exit(): Parameters<typeof Presence.transition>[1] {
        return {
            pose: { opacity: 0 },
            timing: motion.hover,
            freezeTransform: true,
        };
    }

    // #endregion

    // #region Constructors

    /** Measures the preview and registers it as a target for the pointer. */
    public constructor(slot: PreviewSurfaceProps) {
        this.slot = slot;
        this.element = $state<HTMLDivElement>();
        this.height = $state(PreviewSurfaceModel.estimatedHeight);
        this.width = $derived(
            Math.min(this.preferredWidth, Math.max(0, (innerWidth.current ?? 0) - spacing.small * 2)),
        );
        this.opensTrailing = $derived(!this.slot.appearance.current.sidebarOnRight);
        this.left = $derived(
            Math.max(
                spacing.small,
                Math.min(
                    this.opensTrailing ? this.slot.edge + spacing.small : this.slot.edge - this.width - spacing.small,
                    (innerWidth.current ?? 0) - this.width - spacing.small,
                ),
            ),
        );
        this.top = $derived(
            Math.max(
                spacing.small,
                Math.min(
                    this.slot.row.top - PreviewSurfaceModel.rise,
                    (innerHeight.current ?? 0) - this.height - spacing.small,
                ),
            ),
        );
        this.origin = $derived(
            `${this.opensTrailing ? "0%" : "100%"} ${Math.max(0, Math.min(this.slot.row.top + this.slot.row.height / 2 - this.top, this.height))}px`,
        );
        $effect(() => {
            const card = this.element;
            this.slot.state.card = card;
            return () => {
                if (this.slot.state.card === card) this.slot.state.card = undefined;
            };
        });
    }

    // #endregion

    // #region Actions - Pointer

    /** Keeps the card and its parent open while the pointer arrives. */
    public enter(): void {
        this.slot.parent?.enterCard();
        this.slot.state.enterCard();
    }

    /** Lets the card and its parent dismiss after the pointer leaves. */
    public leave(): void {
        this.slot.state.leaveCard();
        this.slot.parent?.leaveCard();
    }

    // #endregion
}
