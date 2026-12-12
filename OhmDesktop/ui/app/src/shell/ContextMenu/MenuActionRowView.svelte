<script lang="ts">
    import type { MenuActionRow } from "@ohm/contracts";

    import { ShortcutKeys } from "../../core/ShortcutKeys";
    import MenuIconView from "./MenuIconView.svelte";
    import MenuItemRow from "./MenuItemRow.svelte";
    import type { MenuPanel } from "./MenuPanel.svelte";

    /** A row that does something when chosen: its icon, its title, and the keys of the command it runs. */
    let { row, panel, index }: { row: MenuActionRow; panel: MenuPanel; index: number } = $props();

    const keys = $derived(ShortcutKeys.menuText(row.keys));
    const keyShortcuts = $derived(ShortcutKeys.accessibilityText(row.keys));
</script>

<MenuItemRow {panel} {index} {keyShortcuts} enabled={row.isEnabled}>
    <MenuIconView icon={row.icon} />
    <span class="context-menu-title">{row.title}</span>
    {#if keys}<span class="context-menu-keys" aria-hidden="true">{keys}</span>{/if}
</MenuItemRow>
