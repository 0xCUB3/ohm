<script lang="ts">
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { EnginePageMenuRow } from "./EnginePageMenuRow";
    import MenuItemRow from "./MenuItemRow.svelte";
    import type { MenuPanel } from "./MenuPanel.svelte";

    /**
     * A row of a page's engine that does something when chosen, or is on or
     * off: its symbol, Chromium's title, and its keys.
     */
    let {
        row,
        checkable,
        exclusive,
        panel,
        index,
    }: { row: EnginePageMenuRow; checkable: boolean; exclusive: boolean; panel: MenuPanel; index: number } = $props();
</script>

<MenuItemRow
    {panel}
    {index}
    keyShortcuts={row.keyShortcuts}
    enabled={row.isEnabled}
    {checkable}
    {exclusive}
    checked={row.isChecked}
>
    <span class="context-menu-icon" aria-hidden="true"><SymbolIcon name={row.symbol} role={glyphs.menu} /></span>
    <span class="context-menu-title">{row.title}</span>
    {#if row.keys}<span class="context-menu-keys" aria-hidden="true">{row.keys}</span>{/if}
</MenuItemRow>
