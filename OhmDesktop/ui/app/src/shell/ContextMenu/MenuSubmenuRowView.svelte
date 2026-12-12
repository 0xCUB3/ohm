<script lang="ts">
    import type { MenuSubmenuRow } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import MenuIconView from "./MenuIconView.svelte";
    import MenuItemRow from "./MenuItemRow.svelte";
    import type { MenuPanel } from "./MenuPanel.svelte";

    /** A row that opens a submenu beside it, such as Move to Space, with the chevron at its end. */
    let { row, panel, index }: { row: MenuSubmenuRow; panel: MenuPanel; index: number } = $props();
</script>

<MenuItemRow {panel} {index} enabled={row.isEnabled} opensSubmenu>
    <MenuIconView icon={row.icon} />
    <span class="context-menu-title">{row.title}</span>
    <span class="context-menu-chevron" aria-hidden="true">
        <SymbolIcon name="chevron.right" role={glyphs.menuAccessory} />
    </span>
</MenuItemRow>
