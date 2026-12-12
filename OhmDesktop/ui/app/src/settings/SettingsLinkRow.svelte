<script lang="ts">
    import type { SettingsLinkControl, SettingsRow } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";

    /**
     * A row that leaves Settings for a page on the web (`SettingsLinkControl`),
     * as the Mac's `BrowserAboutLinkLabel`: its title, and an arrow at its end
     * that says it leaves.
     */
    let { row, control, page }: { row: SettingsRow; control: SettingsLinkControl; page: SettingsPageModel } = $props();
</script>

<button
    type="button"
    class="settings-row settings-link-row"
    data-testid={row.item.accessibilityIdentifier ?? undefined}
    disabled={!row.isEnabled}
    onclick={() => page.commit(control.open)}
>
    <span class="settings-row-text">
        <span class="settings-row-title">{row.title}</span>
        {#if row.subtitle}<span class="settings-row-subtitle">{row.subtitle}</span>{/if}
    </span>
    <SymbolIcon name="arrow.up.right" size={12} class="settings-row-chevron" />
</button>
