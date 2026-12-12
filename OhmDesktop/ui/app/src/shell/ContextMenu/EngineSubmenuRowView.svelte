<script lang="ts">
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { EnginePageMenuRow } from "./EnginePageMenuRow";
    import MenuItemRow from "./MenuItemRow.svelte";
    import type { MenuPanel } from "./MenuPanel.svelte";

    /** A row of a page's engine that opens a submenu beside it, such as Spelling, with the chevron at its end. */
    let { row, panel, index }: { row: EnginePageMenuRow; panel: MenuPanel; index: number } = $props();
</script>

<MenuItemRow {panel} {index} enabled={row.isEnabled} opensSubmenu>
    <span class="context-menu-icon" aria-hidden="true"><SymbolIcon name={row.symbol} role={glyphs.menu} /></span>
    <span class="context-menu-title">{row.title}</span>
    <span class="context-menu-chevron" aria-hidden="true">
        <SymbolIcon name="chevron.right" role={glyphs.menuAccessory} />
    </span>
</MenuItemRow>
