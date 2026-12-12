<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow, SpaceState } from "@ohm/contracts";

    import type { Session } from "../Session";
    import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { Button, Row } from "./controls";
    import { WebsiteDataList } from "./WebsiteDataList.svelte";

    /** The sites that keep data in a Space (`SettingsSurface.websiteData`), as the Mac's BrowserWebsiteDataSection. */
    let {
        row,
        session,
        menus,
        spaceOf,
    }: { row: SettingsRow; session: Session; menus: CoreMenuPresenter; spaceOf: () => SpaceState } = $props();

    const sites = new WebsiteDataList(
        untrack(() => session),
        untrack(() => menus),
        untrack(() => spaceOf),
    );
</script>

{#if !sites.isListed}
    <div class="settings-row settings-progress-row">
        <span class="settings-progress" role="progressbar" aria-label={sites.loadingName}></span>
    </div>
{:else}
    {#if sites.isEmpty}
        <Row>{#snippet title()}<span class="settings-secondary-text">{sites.emptyText}</span>{/snippet}</Row>
    {:else}
        {#if sites.hasSites}
            <div class="settings-row">
                <span class="settings-search-field settings-row-search">
                    <SymbolIcon name="magnifyingglass" size={13} />
                    <input bind:value={sites.query} placeholder={sites.searchTitle} aria-label={sites.searchTitle} />
                </span>
            </div>
            {#each sites.matching as site (site.site)}
                <!-- svelte-ignore a11y_no_static_element_interactions -->
                <div class="settings-row" oncontextmenu={(event) => sites.openMenu(site, event)}>
                    <div class="settings-row-text">
                        <span class="settings-row-title settings-truncates">{site.site}</span>
                        <span class="settings-row-subtitle settings-truncates">{sites.kinds(site)}</span>
                    </div>
                    <button
                        type="button"
                        class="settings-button"
                        disabled={sites.isRemoving || !row.isEnabled}
                        aria-label={sites.removeName(site)}
                        onclick={() => sites.remove(site)}
                    >
                        {sites.removeTitle}
                    </button>
                </div>
            {/each}
        {/if}
        <div class="settings-row settings-actions-row">
            <span class="settings-actions-status">
                {#if sites.removalFailed}<SymbolIcon name="exclamationmark.triangle" size={11} />
                    {sites.failureText}{/if}
            </span>
            <Button destructive disabled={sites.isRemoving || !row.isEnabled} onClick={() => void sites.askRemoveAll()}>
                {sites.removeAllTitle}
            </Button>
        </div>
    {/if}
{/if}
{#if sites.isListed && !sites.isComplete}
    <div class="settings-row"><span class="settings-actions-status">{sites.missingText}</span></div>
{/if}
