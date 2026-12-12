<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow } from "@ohm/contracts";

    import type { Session } from "../Session";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { BlockingSitesModel } from "./BlockingSitesModel.svelte";
    import { Row } from "./controls";

    /** Sites where Ohm blocks nothing (`SettingsSurface.blockingSites`), as the Mac's BrowserBlockingSitesSettingsSection. */
    let { row, session }: { row: SettingsRow; session: Session } = $props();

    const sites = new BlockingSitesModel(untrack(() => session));
</script>

{#if sites.isSearchable}
    <div class="settings-row">
        <span class="settings-search-field settings-row-search">
            <SymbolIcon name="magnifyingglass" size={13} />
            <input
                value={sites.query}
                placeholder={sites.searchPlaceholder}
                aria-label={sites.searchPlaceholder}
                disabled={!row.isEnabled}
                oninput={(event) => sites.setQuery(event.currentTarget.value)}
            />
        </span>
    </div>
{/if}
{#each sites.matches as site (sites.displayName(site))}
    <div class="settings-row">
        <span class="settings-row-title settings-truncates">{sites.displayName(site)}</span>
        <button
            type="button"
            class="settings-icon-button"
            disabled={!row.isEnabled}
            aria-label={sites.turnOnLabel(site)}
            title={sites.turnOnLabel(site)}
            onclick={() => sites.turnOnBlocking(site)}
        >
            <SymbolIcon name="shield" size={15} />
        </button>
    </div>
{/each}
{#if sites.emptyNotice}
    <Row>
        {#snippet title()}<span class="settings-secondary-text">{sites.emptyNotice}</span>{/snippet}
    </Row>
{/if}
