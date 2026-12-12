<script lang="ts">
    import MenuItemRow from "../shell/ContextMenu/MenuItemRow.svelte";
    import type { MenuPanel } from "../shell/ContextMenu/MenuPanel.svelte";

    /** One time range in Clear browsing data's menu: the checkmark on the chosen one, and its title. */
    let { title, checked, panel, index }: { title: string; checked: boolean; panel: MenuPanel; index: number } =
        $props();
</script>

<MenuItemRow {panel} {index} enabled checkable exclusive {checked}>
    <span class="context-menu-title">{title}</span>
</MenuItemRow>
