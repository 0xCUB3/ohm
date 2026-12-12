<script lang="ts">
    import { TabIcon } from "../shell/Sidebar";
    import SymbolIcon from "../SymbolIcon.svelte";
    import type { ArchiveRowModel } from "./ArchiveRowModel";

    /**
     * One archived tab's row in the sidebar's Archive list, drawing the core's
     * ArchiveUtilityRow and restoring its tab on activation.
     */
    let { model }: { model: ArchiveRowModel } = $props();
</script>

<button class="utility-row" aria-label={model.row.accessibilityLabel} onclick={() => void model.restore()}>
    <span class="utility-row-icon">
        <TabIcon session={model.session} tab={model.row.archivedTab.tab} pageId={null} />
    </span>
    <span class="utility-row-text">
        <span class="utility-row-title">{model.row.title}</span>
        <span class="utility-row-subtitle" style:color={model.subtitleColor}>
            <SymbolIcon name={model.row.subtitleSymbol} size={9} strokeWidth={2.5} />{` ${model.row.subtitle}`}
        </span>
    </span>
    <span class="utility-row-trailing"><SymbolIcon name={model.row.trailingSymbol} size={13} /></span>
</button>
