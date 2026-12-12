<script lang="ts" module>
    export type { ColumnCard } from "./PageColumnsModel.svelte";
</script>

<script lang="ts">
    import { type Snippet, untrack } from "svelte";

    import type { BrandColor } from "@ohm/contracts";
    import { motion as tokens } from "@ohm/design";

    import { Presence } from "../animation/Presence";
    import { BrandColorStyle } from "../appearance/BrandColorStyle";
    import SymbolIcon from "../SymbolIcon.svelte";
    import type { ColumnGapSlot, ColumnMemberSlot, ColumnPlaceholderSlot } from "./ColumnEntry";
    import ExtensionSidePanel from "./ExtensionActions/ExtensionSidePanel.svelte";
    import type { WindowExtensionPanels } from "./ExtensionActions/WindowExtensionPanels.svelte";
    import { type ColumnCard, PageColumnsModel } from "./PageColumnsModel.svelte";
    import { RowMotion } from "./RowMotion";
    import type { SpaceCards } from "./SpaceCards";
    import type { SplitCardDragContext } from "./SplitCardDrag.svelte";
    import SplitDivider from "./SplitDivider.svelte";
    import type { WindowSplitColumns } from "./WindowSplitColumns";

    /**
     * The Mac's BrowserSplitColumnsView: the cards a window shows for a Space in
     * a row, a Split View's members side by side or a tab alone, with the page
     * frame's gap between them and a divider in each gap.
     */
    let {
        splitColumns,
        cards,
        focusedTabId,
        accent,
        interactive,
        onFocus,
        renderCard,
        reorder,
        children,
        extensionPanels,
    }: {
        splitColumns: WindowSplitColumns;
        cards: SpaceCards;
        focusedTabId: string | null;
        accent: BrandColor;
        /** Whether the row is the window's own, which focuses and resizes, rather than another Space's in passing. */
        interactive: boolean;
        /** Makes a card the focused one; `byPointer` when the pointer only moved onto it. */
        onFocus: (tabId: string, byPointer: boolean) => void;
        reorder?: SplitCardDragContext;
        renderCard: Snippet<[tabId: string, card: ColumnCard]>;
        /** What layers over the whole row, such as the window's notices. */
        children?: Snippet;
        extensionPanels?: WindowExtensionPanels;
    } = $props();

    const model = new PageColumnsModel(
        untrack(() => splitColumns),
        {
            get cards() {
                return cards;
            },
            get interactive() {
                return interactive;
            },
            get extensionPanels() {
                return extensionPanels;
            },
            get reorder() {
                return reorder;
            },
            focus(tabId, byPointer) {
                onFocus(tabId, byPointer);
            },
        },
    );
</script>

{#snippet member(slot: ColumnMemberSlot)}
    {@const focused = slot.tabId === focusedTabId}
    <!-- A press in a card, or its page taking the keys, focuses it, and the event goes on to the page. -->
    <!-- svelte-ignore a11y_no_static_element_interactions -->
    <div
        class={["page-column", focused && "focused", model.reorder.carries(slot.index) && "split-card-carried"]}
        data-tab-id={slot.tabId}
        data-column-entry={slot.key}
        {@attach (element) => model.placement.attach(element)}
        style:flex-basis={model.basis(slot.index)}
        style:flex-grow={slot.fraction}
        style:translate={model.reorder.translation(slot.index)}
        in:Presence.transition={{ pose: { opacity: 0 }, timing: model.transition }}
        out:RowMotion.liftOut={{ pose: { opacity: 0 }, timing: model.transition }}
        onpointerdowncapture={() => model.focusCard(slot.tabId, false)}
        onfocusincapture={() => model.focusCard(slot.tabId, false)}
        onpointerenter={() => model.focusCard(slot.tabId, true)}
    >
        {#if reorder && model.several}
            <!-- Move Split Card Left and Right already provide keyboard reordering. -->
            <div class="split-card-grip" aria-hidden="true"></div>
        {/if}
        {@render renderCard(slot.tabId, { focused, transition: model.pageTransition, fixedViewport: model.several })}
    </div>
{/snippet}

{#snippet dropColumn(slot: ColumnPlaceholderSlot)}
    <!-- The drag that summoned it owns every event, so the column takes none. -->
    <div
        class="page-column page-placeholder"
        data-column-entry={slot.key}
        {@attach (element) => model.placement.attach(element)}
        style:flex-basis={model.basis(slot.index)}
        style:flex-grow={slot.fraction}
        aria-label={model.addToSplitViewLabel}
        in:Presence.transition={{ pose: { opacity: 0 }, timing: tokens.collection }}
        out:RowMotion.liftOut={{ pose: { opacity: 0 }, timing: tokens.collection }}
    >
        <div class="page-placeholder-card">
            <SymbolIcon name="rectangle.split.2x1" size={22} strokeWidth={1.5} />
            <span>{model.addToSplitViewLabel}</span>
        </div>
    </div>
{/snippet}

{#snippet gap(slot: ColumnGapSlot)}
    <SplitDivider
        entryKey={slot.key}
        placement={model.placement}
        index={slot.divider ?? 0}
        interactive={interactive && !model.held && slot.divider !== null}
        shows={slot.divider !== null}
        draft={model.draft}
        transition={model.transition}
    />
{/snippet}

<!-- The focused card's ring, in the Space's colour, is its outline (styles.css). -->
<!-- svelte-ignore a11y_no_noninteractive_tabindex -->
<div
    bind:this={model.row}
    bind:clientWidth={model.rowWidth}
    class={`page-columns${model.several || model.placeholder !== null ? " split" : ""}${model.several ? " several" : ""}`}
    class:split-card-reorderable={reorder && model.several}
    class:split-card-dragging={model.reorder.active}
    style:--split-accent={BrandColorStyle.css(accent, 0.9)}
    role={model.several ? "group" : undefined}
    aria-label={model.columnsLabel}
    tabindex={reorder && model.several ? -1 : undefined}
    onpointerdowncapture={(event) => model.reorder.begin(event, event.currentTarget)}
>
    <!-- Each entry's block stays in its own mount point. Its attachment places
         the element in the row, where an atomic move can keep the guest live. -->
    <div hidden bind:this={model.placement.anchor}>
        {#each model.entries as entry (entry.key)}
            <div>
                {#if entry.member}
                    {@render member(entry.member)}
                {/if}
                {#if entry.placeholder}
                    {@render dropColumn(entry.placeholder)}
                {/if}
                {#if entry.gap}
                    {@render gap(entry.gap)}
                {/if}
            </div>
        {/each}
    </div>
    {#if interactive && extensionPanels && extensionPanels.panel && model.panelWidth > 0}
        {#key extensionPanels.panel.contentId}
            <ExtensionSidePanel
                panels={extensionPanels}
                panel={extensionPanels.panel}
                width={model.panelWidth}
                maximumWidth={model.panelMaximumWidth}
            />
        {/key}
    {/if}
    {@render children?.()}
</div>

<style>
    .split-card-reorderable > :global(.page-column[data-tab-id]) {
        grid-template-rows: auto minmax(0, 1fr);
    }

    .split-card-reorderable > :global(.page-column:has(> .split-address-toolbar)) {
        grid-template-rows: auto auto minmax(0, 1fr);
    }

    .split-card-grip {
        display: grid;
        place-items: center;
        justify-self: center;
        width: calc(var(--ohm-space-large) * 3);
        height: var(--ohm-space-large);
        cursor: grab;
    }

    .split-card-grip::before {
        width: calc(var(--ohm-space-large) * 2);
        height: max(1px, var(--page-seam));
        border-radius: var(--ohm-radius-control);
        background: var(--ohm-display-ink);
        opacity: var(--ohm-opacity-unfocused-chrome);
        content: "";
    }

    .split-card-grip:hover::before {
        opacity: 1;
    }

    .split-card-dragging {
        cursor: grabbing;
        outline: none;
    }

    .split-card-dragging > :global(.split-divider) {
        visibility: hidden;
    }

    .split-card-dragging > :global(.page-column[data-tab-id]) {
        pointer-events: none;
    }

    .split-card-dragging > :global(.split-card-carried) {
        z-index: 3;
    }
</style>
