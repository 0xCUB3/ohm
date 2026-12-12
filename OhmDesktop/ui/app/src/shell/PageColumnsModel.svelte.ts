import { untrack } from "svelte";

import { SidebarChromeLabel } from "@ohm/contracts";
import { motion as tokens } from "@ohm/design";

import type { Timing } from "../animation/MotionTypes";
import { SpringAnimation } from "../animation/SpringAnimation";
import { CardIdentities } from "./CardIdentities";
import { CardSnapHold } from "./CardSnapHold";
import { ColumnEntry } from "./ColumnEntry";
import { ColumnPlacement } from "./ColumnPlacement.svelte";
import type { WindowExtensionPanels } from "./ExtensionActions/WindowExtensionPanels.svelte";
import { PointerHold } from "./PointerHold";
import { RowMotion } from "./RowMotion";
import type { SpaceCards } from "./SpaceCards";
import { SplitCardDrag, type SplitCardDragContext } from "./SplitCardDrag.svelte";
import { SplitColumnLayout } from "./SplitColumnLayout";
import { SplitDividerDraft } from "./SplitDividerDraft.svelte";
import { SplitDropZone } from "./SplitDropZone";
import type { WindowSplitColumns } from "./WindowSplitColumns";

/** What the row hands each card it draws. */
export interface ColumnCard {
    /** Whether the card is the one the window's chrome speaks for. */
    readonly focused: boolean;
    /** How the card moves into the place the row gives it. */
    readonly transition: Timing;
    /** Whether the embed takes its viewport size from the layout box during column motion. */
    readonly fixedViewport: boolean;
}

/** Reactive inputs supplied to a page columns row. */
export interface PageColumnsSource {
    readonly cards: SpaceCards;
    readonly interactive: boolean;
    readonly reorder: SplitCardDragContext | undefined;
    readonly extensionPanels: WindowExtensionPanels | undefined;
    focus(tabId: string, byPointer: boolean): void;
}

/**
 * Coordinates the Split View column row's slot layout, divider drag draft,
 * drop-column placeholder, card identities, and FLIP row motion.
 */
export class PageColumnsModel {
    // #region Static Variables

    private static readonly instant: Timing = { duration: 0 };

    // #endregion

    // #region Variables

    private readonly splitColumns: WindowSplitColumns;
    private readonly source: PageColumnsSource;
    private readonly identities: CardIdentities;
    private readonly motion: RowMotion;
    private readonly centers = new Map<HTMLElement, DOMRect>();
    private readonly translations = new Map<HTMLElement, SpringAnimation>();
    private drawnMembers: readonly string[];
    private drawnPlaceholder: number | null;
    private drawnGap: number | null = null;
    private settlesCarry = false;
    private snapsLayout = false;
    private measured = $state(0);

    /** The divider drag draft coordinating live column resizing. */
    public readonly draft: SplitDividerDraft;
    public readonly reorder: SplitCardDrag;
    public readonly placement = new ColumnPlacement();

    /** The mounted `.page-columns` container element. */
    public row = $state<HTMLDivElement | undefined>(undefined);

    /** The measured CSS pixel width of the `.page-columns` container. */
    public rowWidth = $state(0);

    /** The transition timing settled for the current layout pass. */
    public transition = $state.raw<Timing>(tokens.chrome);

    /** The column supplies motion so its embedded page keeps its committed viewport size. */
    public readonly pageTransition = PageColumnsModel.instant;

    /** The stable identity keys and settle flag for the current card set. */
    private readonly identity = $derived.by(() => {
        const keys = this.identities.cards(this.source.cards.tabIds);
        return { keys, settles: this.identities.settles };
    });

    /** Whether a pointer drag is currently active anywhere in the window. */
    public get held(): boolean {
        return PointerHold.shared.isHeld;
    }

    /** The column shares, including a local width awaiting core publication. */
    private get shares(): readonly number[] {
        return this.draft.sharesFor(this.source.cards) ?? this.source.cards.shares;
    }

    /** The drop placeholder index while an interactive lift aims at this window's cards, or null. */
    public get placeholder(): number | null {
        const aimed = SplitDropZone.shared.indexFor(this.splitColumns.windowId);
        return this.source.interactive && aimed !== null && aimed <= this.source.cards.tabIds.length ? aimed : null;
    }

    /** Whether more than one tab card is currently shown side by side. */
    public get several(): boolean {
        return this.source.cards.tabIds.length > 1;
    }

    private readonly slotShares = $derived.by(() => {
        const placeholder = this.placeholder;
        return placeholder === null ? this.shares : SplitColumnLayout.inserting(placeholder, this.shares);
    });

    public readonly panelMaximumWidth = $derived.by(() => {
        const panels = this.source.extensionPanels;
        return this.source.interactive && panels?.panel
            ? panels.width.available(this.rowWidth, this.slotShares.length)
            : 0;
    });

    public readonly panelWidth = $derived.by(
        () => this.source.extensionPanels?.width.resolved(this.panelMaximumWidth) ?? 0,
    );

    private readonly memberRowWidth = $derived(
        this.panelWidth ? this.rowWidth - this.panelWidth - SplitColumnLayout.gap : this.rowWidth,
    );

    private readonly widths = $derived.by(() => {
        if (this.placeholder === null && this.draft.liveWidths) return this.draft.liveWidths;
        return this.memberRowWidth > 0 ? SplitColumnLayout.widths(this.memberRowWidth, this.slotShares) : [];
    });

    /** The ordered member, placeholder, and divider entries rendered in the row. */
    public readonly entries = $derived.by<readonly ColumnEntry[]>(() => {
        const placeholder = this.placeholder;
        const slots = this.source.cards.tabIds.map((id, member) => ({ id, member }));
        if (placeholder !== null) slots.splice(placeholder, 0, { id: "", member: -1 });
        const drawn: ColumnEntry[] = [];
        for (let index = 0; index < slots.length; index += 1) {
            const { id, member } = slots[index];
            if (index > 0) {
                drawn.push(
                    ColumnEntry.forGap({
                        // Dividers belong to the boundary so a reorder keeps the same gaps in flow.
                        key: `divider-${index - 1}`,
                        divider: placeholder === null ? member - 1 : null,
                    }),
                );
            }
            const fraction = this.slotShares[index] ?? 1;
            if (id) {
                drawn.push(
                    ColumnEntry.forMember({
                        key: this.identity.keys.get(id) ?? id,
                        tabId: id,
                        index,
                        fraction,
                    }),
                );
            } else {
                drawn.push(ColumnEntry.forPlaceholder({ key: "placeholder", index, fraction }));
            }
        }
        return drawn;
    });

    /** A serialized layout token that changes whenever any entry's key or width changes. */
    private readonly layout = $derived(this.entries.map((entry) => entry.layoutToken(this.widths)).join());

    /** The label shown inside the Split View drop placeholder column. */
    public get addToSplitViewLabel(): string {
        return SidebarChromeLabel.addToSplitView.text;
    }

    /** The accessible label for the columns group when showing multiple cards. */
    public get columnsLabel(): string | undefined {
        return this.several ? SidebarChromeLabel.splitViewColumns.text : undefined;
    }

    // #endregion

    // #region Constructors

    /** Creates the column row model and wires divider updates and pre/post FLIP motion effects. */
    public constructor(splitColumns: WindowSplitColumns, source: PageColumnsSource) {
        this.splitColumns = splitColumns;
        this.source = source;
        this.identities = new CardIdentities();
        this.motion = new RowMotion();
        this.draft = new SplitDividerDraft(splitColumns, () => this.memberRowWidth);
        this.reorder = new SplitCardDrag(
            splitColumns,
            () => (this.source.interactive && this.placeholder === null ? this.source.reorder : undefined),
            () => this.source.cards,
            () => this.memberRowWidth,
        );
        this.drawnMembers = [];
        this.drawnPlaceholder = null;

        $effect.pre(() => this.draft.update(this.source.cards));
        $effect.pre(() => {
            if (this.draft.active !== null) this.draft.reconcileViewport(this.memberRowWidth, this.source.interactive);
        });
        $effect.pre(() => this.measureBeforeDraw());
        $effect(() => this.settleAfterDraw());
        $effect(() => () => this.cancelTranslations());
    }

    // #endregion

    // #region Actions - Interaction

    /** Focuses a card column when the row is interactive. */
    public focusCard(tabId: string, byPointer: boolean): void {
        if (this.source.interactive && !this.reorder.active && (!byPointer || this.draft.active === null))
            this.source.focus(tabId, byPointer);
    }

    // #endregion

    // #region Actions - Layout

    /** Reads the changing column size without rebuilding the row's members. */
    public basis(index: number): string | undefined {
        const width = this.widths[index];
        return width === undefined ? undefined : `${width}px`;
    }

    // #endregion

    // #region Actions - Motion

    private measureBeforeDraw(): void {
        const members = this.source.cards.tabIds;
        const aimed = this.placeholder;
        const dragging =
            this.draft.active !== null ||
            this.draft.committingPointer ||
            this.source.extensionPanels?.width.active === true;
        const pointerHeld = this.held;
        const gap = this.reorder.gapIndex;
        const snapping = CardSnapHold.shared.isSnapping;
        const { settles } = this.identity;
        const snaps = dragging || pointerHeld || snapping;
        // A geometry-only change during a drag or sidebar morph has no FLIP.
        // Structural edits still measure departing parts for their exit.
        if (!snaps) void this.layout;
        untrack(() => {
            const membersChanged =
                this.drawnMembers !== members && !SplitColumnLayout.sameMembers(this.drawnMembers, members);
            const placeholderChanged = this.drawnPlaceholder !== aimed;
            const gapMoved = this.drawnGap !== null && this.drawnGap !== gap;
            this.settlesCarry = gapMoved && gap === null;
            this.drawnGap = gap;
            this.drawnMembers = members;
            this.drawnPlaceholder = aimed;
            this.transition = gapMoved
                ? tokens.collection
                : this.chooseTransition(dragging, membersChanged, settles, placeholderChanged, pointerHeld || snapping);
            this.snapsLayout = snaps && !membersChanged && !placeholderChanged && !gapMoved;
            if (!this.snapsLayout) {
                this.motion.measure(this.row);
                this.centers.clear();
                for (const column of this.row?.querySelectorAll<HTMLElement>(":scope > .page-column[data-tab-id]") ??
                    []) {
                    this.centers.set(column, column.getBoundingClientRect());
                }
            }
            this.measured += 1;
        });
    }

    private settleAfterDraw(): void {
        void this.measured;
        if (!this.placement.place(this.entries)) return;
        untrack(() => {
            if (this.snapsLayout) {
                this.motion.snap();
                this.cancelTranslations();
                return;
            }
            this.motion.settle(this.transition);
            this.settleColumns();
        });
    }

    private settleColumns(): void {
        const timing = this.transition;
        if (!("type" in timing)) {
            this.cancelTranslations();
            return;
        }
        for (const [column, before] of this.centers) {
            const prior = this.translations.get(column);
            const velocity = prior?.sample()?.velocity;
            prior?.cancel();
            this.translations.delete(column);
            if (!column.isConnected || column.inert || column.classList.contains("split-card-carried")) continue;
            const after = column.getBoundingClientRect();
            const dx = before.left + before.width / 2 - (after.left + after.width / 2);
            const dy = this.settlesCarry ? before.top - after.top : 0;
            if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5 && !velocity?.some(Boolean)) continue;
            const flight = new SpringAnimation(column);
            this.translations.set(column, flight);
            flight.play(
                timing,
                [dx, dy],
                [0, 0],
                ([x, y]) => ({ transform: `translate(${x}px, ${y}px)` }),
                velocity,
                () => this.translations.delete(column),
            );
        }
        this.centers.clear();
    }

    private cancelTranslations(): void {
        for (const animation of this.translations.values()) animation.cancel();
        this.translations.clear();
        this.centers.clear();
    }

    private chooseTransition(
        dragging: boolean,
        membersChanged: boolean,
        settles: boolean,
        placeholderChanged: boolean,
        snaps: boolean,
    ): Timing {
        if (dragging) return PageColumnsModel.instant;
        if (membersChanged) return settles ? tokens.collection : PageColumnsModel.instant;
        if (placeholderChanged) return tokens.collection;
        return snaps ? PageColumnsModel.instant : tokens.chrome;
    }

    // #endregion
}
