<script lang="ts">
    import MenuItemRow from "../shell/ContextMenu/MenuItemRow.svelte";
    import type { MenuPanel } from "../shell/ContextMenu/MenuPanel.svelte";
    import SymbolIcon from "../SymbolIcon.svelte";

    /** A row's "Reset to Default" in its menu: the reset's arrow, then its title. */
    let { title, panel, index }: { title: string; panel: MenuPanel; index: number } = $props();
</script>

<MenuItemRow {panel} {index} enabled>
    <span class="context-menu-icon" aria-hidden="true">
        <SymbolIcon name="arrow.counterclockwise" size={14} />
    </span>
    <span class="context-menu-title">{title}</span>
</MenuItemRow>
