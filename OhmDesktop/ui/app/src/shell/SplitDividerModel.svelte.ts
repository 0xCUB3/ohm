import { SidebarLabel, TextFormat } from "@ohm/contracts";

import type { Timing } from "../animation/MotionTypes";
import { SplitColumnLayout } from "./SplitColumnLayout";
import type { SplitDividerDraft } from "./SplitDividerDraft.svelte";

/** Reactive props supplied to a split divider by its column row. */
export interface SplitDividerSource {
    readonly index: number;
    readonly interactive: boolean;
    readonly transition: Timing;
}

/**
 * Owns the split divider's accessibility formatting, layout metrics, and
 * exit-transition timing so a leaving divider fades on the row's last motion.
 */
export class SplitDividerModel {
    // #region Variables

    private readonly draft: SplitDividerDraft;
    private readonly source: SplitDividerSource;
    private readonly text: TextFormat;
    private shownTransition: Timing;

    /** Whether this divider is currently being dragged. */
    public get active(): boolean {
        return this.draft.active === this.source.index;
    }

    /** The accessible label for the divider separator. */
    public get label(): string {
        return SidebarLabel.resizeColumns.text;
    }

    /** The accessible description of which divider position this handle controls. */
    public get valueText(): string {
        return this.text.format(SidebarLabel.dividerPosition.text, [this.source.index + 1]);
    }

    /** The hit width of the divider handle in CSS pixels. */
    public get handleHitWidth(): number {
        return SplitColumnLayout.handleHitWidth;
    }

    /** The horizontal offset centering the hit area over the column gap. */
    public get handleLeft(): number {
        return (SplitColumnLayout.gap - SplitColumnLayout.handleHitWidth) / 2;
    }

    // #endregion

    // #region Constructors

    /** Creates the presentation model for one split divider handle. */
    public constructor(draft: SplitDividerDraft, source: SplitDividerSource) {
        this.draft = draft;
        this.source = source;
        this.text = TextFormat.shared;
        this.shownTransition = source.transition;

        // A divider that leaves fades on the row's motion as it last stood with it.
        $effect(() => {
            this.shownTransition = this.source.transition;
        });
    }

    // #endregion

    // #region Actions - Transitions

    /** Returns the exit transition options using the last transition shown for this divider. */
    public leaving(): { readonly pose: { readonly opacity: number }; readonly timing: Timing } {
        return { pose: { opacity: 0 }, timing: this.shownTransition };
    }

    // #endregion

    // #region Actions - Input

    /** Begins a drag if the divider is interactive. */
    public begin(event: PointerEvent & { currentTarget: HTMLDivElement }): void {
        if (this.source.interactive) this.draft.begin(this.source.index, event);
    }

    /** Updates an active drag. */
    public move(event: PointerEvent): void {
        this.draft.move(event);
    }

    /** Commits an active drag on pointer release. */
    public release(event: PointerEvent): void {
        this.draft.release(event);
    }

    /** Cancels an active drag on pointer cancellation or capture loss. */
    public cancel(event: PointerEvent): void {
        this.draft.cancel(event);
    }

    /** Steps the divider with the keyboard if the divider is interactive. */
    public step(event: KeyboardEvent & { currentTarget: HTMLElement }): void {
        if (this.source.interactive) this.draft.step(this.source.index, event);
    }

    // #endregion
}
