<script lang="ts">
    import { SpaceIdentityIcon } from "../../spaces/SpaceIdentity";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { SetupImportModel } from "../SetupImportModel.svelte";

    /** The Space review under Bring Tabs, as the Mac's BrowserSetupSourcePage presents it. */
    let { model }: { model: SetupImportModel } = $props();
</script>

{#if model.review}
    <div class="setup-page-content">
        <h2 class="setup-page-heading">{model.review.title}</h2>
        <section class="settings-group">
            <div class="settings-card setup-list">
                {#each model.spaces as space (space.source.id)}
                    {@const shown = model.isShowing(space)}
                    <button
                        type="button"
                        class="setup-row setup-space-row"
                        aria-pressed={shown}
                        onclick={() => void model.show(space)}
                    >
                        <SpaceIdentityIcon
                            symbol={space.customization.symbol}
                            branding={space.customization.branding}
                            paint={space.source.settings.paint}
                            size={26}
                        />
                        <span class="space-detail">
                            <span class="setup-space-name">{space.shownName}</span>
                            <span class="settings-footer">{model.detail(space)}</span>
                        </span>
                        {#if shown}<SymbolIcon name="eye.fill" size={13} />{/if}
                    </button>
                {/each}
            </div>
        </section>
        {#if model.shownSpace && model.shownTabs.length}
            <ul class="settings-card setup-list review-tabs" aria-label={model.shownSpace.shownName}>
                {#each model.shownTabs as tab (tab.id)}
                    <li class="setup-list-item" title={tab.url ?? undefined}>{tab.displayTitle}</li>
                {/each}
            </ul>
        {/if}
        {#each model.review.leftOut as item (item)}
            <p class="settings-footer">{item.name} · {model.reason(item)}</p>
        {/each}
        {#if model.failure}<p class="setup-error" role="alert">{model.failure}</p>{/if}
    </div>
{/if}

<style>
    .space-detail {
        display: grid;
        flex: 1;
        min-width: 0;
        text-align: start;
    }

    .review-tabs {
        list-style: none;
    }

    .review-tabs li {
        overflow: hidden;
        white-space: nowrap;
        text-overflow: ellipsis;
    }
</style>
