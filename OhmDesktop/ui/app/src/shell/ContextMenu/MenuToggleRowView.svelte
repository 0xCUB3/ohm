<script lang="ts">
    import type { MenuToggleRow } from "@ohm/contracts";

    import { ShortcutKeys } from "../../core/ShortcutKeys";
    import MenuIconView from "./MenuIconView.svelte";
    import MenuItemRow from "./MenuItemRow.svelte";
    import type { MenuPanel } from "./MenuPanel.svelte";

    /** A row that is on or off, with the checkmark when it is on, before its icon and title. */
    let { row, panel, index }: { row: MenuToggleRow; panel: MenuPanel; index: number } = $props();

    const keys = $derived(ShortcutKeys.menuText(row.keys));
    const keyShortcuts = $derived(ShortcutKeys.accessibilityText(row.keys));
</script>

<MenuItemRow {panel} {index} {keyShortcuts} enabled={row.isEnabled} checkable checked={row.isChecked}>
    <MenuIconView icon={row.icon} />
    <span class="context-menu-title">{row.title}</span>
    {#if keys}<span class="context-menu-keys" aria-hidden="true">{keys}</span>{/if}
</MenuItemRow>
