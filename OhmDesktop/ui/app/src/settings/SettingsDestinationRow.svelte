<script lang="ts">
    import type { SettingsDestinationControl, SettingsRow } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";

    /**
     * A row that opens another Settings page (`SettingsDestinationControl`), as
     * the Mac's navigation rows in a grouped settings form.
     */
    let { row, control, page }: { row: SettingsRow; control: SettingsDestinationControl; page: SettingsPageModel } =
        $props();
</script>

<button
    type="button"
    class="settings-row settings-link-row"
    data-testid={row.item.accessibilityIdentifier ?? undefined}
    disabled={!row.isEnabled}
    onclick={() => page.open(control.destination)}
>
    <span class="settings-row-text">
        <span class="settings-row-title">{row.title}</span>
        {#if row.subtitle}<span class="settings-row-subtitle">{row.subtitle}</span>{/if}
    </span>
    <SymbolIcon name="chevron.right" size={12} class="settings-row-chevron" />
</button>
