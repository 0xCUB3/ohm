<script lang="ts">
    import SymbolIcon from "../SymbolIcon.svelte";
    import type { HistoryRowModel } from "./HistoryRowModel";

    /**
     * One visit's row in the sidebar's History list, drawing the core's
     * HistoryUtilityRow and opening its visit on activation.
     */
    let { model }: { model: HistoryRowModel } = $props();
</script>

<button class="utility-row" aria-label={model.row.accessibilityLabel} onclick={() => model.open()}>
    <span class="utility-row-icon"><SymbolIcon name="globe" size={16} /></span>
    <span class="utility-row-text">
        <span class="utility-row-title">{model.row.title}</span>
        <span class="utility-row-subtitle">{model.row.subtitle}</span>
    </span>
    <span class="utility-row-trailing tertiary"><SymbolIcon name={model.row.trailingSymbol} size={13} /></span>
</button>
