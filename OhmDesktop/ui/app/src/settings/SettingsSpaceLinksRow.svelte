<script lang="ts">
    import type { SettingsRow, SettingsSpaceLinksControl } from "@ohm/contracts";

    import MenuIconView from "../shell/ContextMenu/MenuIconView.svelte";
    import SymbolIcon from "../SymbolIcon.svelte";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";

    /**
     * One row for each of the window's Spaces (`SettingsSpaceLinksControl`), each
     * opening that Space's own tab, as the Mac's Privacy page leads to each
     * Space's Privacy: the Space's ohm and name, and a chevron at its end.
     */
    let { row, control, page }: { row: SettingsRow; control: SettingsSpaceLinksControl; page: SettingsPageModel } =
        $props();
</script>

{#each control.links as link (link.spaceId)}
    <button
        type="button"
        class="settings-row settings-link-row"
        data-testid={link.accessibilityIdentifier}
        disabled={!row.isEnabled}
        onclick={() => page.openSpace(link.spaceId, link.tab)}
    >
        <MenuIconView icon={link.ohm} />
        <span class="settings-row-text">
            <span class="settings-row-title">{link.name}</span>
        </span>
        <SymbolIcon name="chevron.right" size={12} class="settings-row-chevron" />
    </button>
{/each}
