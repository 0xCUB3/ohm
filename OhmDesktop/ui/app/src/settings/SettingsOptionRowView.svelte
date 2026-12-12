<script lang="ts">
    import type { SettingsOption } from "@ohm/contracts";

    import MenuIconView from "../shell/ContextMenu/MenuIconView.svelte";
    import MenuItemRow from "../shell/ContextMenu/MenuItemRow.svelte";
    import type { MenuPanel } from "../shell/ContextMenu/MenuPanel.svelte";

    /** One option of a Settings row's menu: the checkmark on the chosen one, its icon where it has one, its title. */
    let { option, panel, index }: { option: SettingsOption; panel: MenuPanel; index: number } = $props();
</script>

<MenuItemRow {panel} {index} enabled checkable exclusive checked={option.isSelected}>
    {#if option.icon}<MenuIconView icon={option.icon} />{/if}
    <span class="context-menu-title">{option.title}</span>
</MenuItemRow>
