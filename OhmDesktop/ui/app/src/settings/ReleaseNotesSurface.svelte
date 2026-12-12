<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import type { ReleasePages } from "../updates/ReleasePages";

    /** About's What's New link, as the Mac's BrowserAboutSettingsPane draws it. */
    let { row, releasePages }: { row: SettingsRow; releasePages: ReleasePages } = $props();
</script>

<button
    type="button"
    class="settings-row settings-link-row"
    data-testid={row.item.accessibilityIdentifier ?? undefined}
    disabled={!row.isEnabled}
    onclick={() => void releasePages.openCurrent()}
>
    <SymbolIcon name="sparkles" size={18} />
    <span class="settings-row-title">{releasePages.aboutTitle}</span>
    <SymbolIcon name="arrow.up.right" size={12} class="settings-row-chevron" />
</button>
