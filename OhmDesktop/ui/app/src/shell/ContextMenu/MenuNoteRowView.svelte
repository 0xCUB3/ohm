<script lang="ts">
    import type { MenuNoteRow } from "@ohm/contracts";

    import MenuIconView from "./MenuIconView.svelte";
    import MenuItemRow from "./MenuItemRow.svelte";
    import type { MenuPanel } from "./MenuPanel.svelte";

    /** A row that only says something, such as how many tabs are selected, as a disabled item does on the Mac. */
    let { row, panel, index }: { row: MenuNoteRow; panel: MenuPanel; index: number } = $props();
</script>

<MenuItemRow {panel} {index} enabled={false}>
    <MenuIconView icon={row.icon} />
    <span class="context-menu-title">{row.title}</span>
</MenuItemRow>
