<script lang="ts">
    import { untrack } from "svelte";

    import type { ShareSourcesOffered } from "@ohm/contracts";

    import type { Session } from "../../Session";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { ShareSourcePickerModel } from "./ShareSourcePickerModel.svelte";
    import type { WindowShareSources } from "./WindowShareSources.svelte";

    const props: {
        session: Session;
        sources: WindowShareSources;
        offer: ShareSourcesOffered;
        shownPageId: () => string | null;
    } = $props();
    const model = untrack(
        () => new ShareSourcePickerModel(props.session, props.sources, props.offer, () => props.shownPageId()),
    );
    const labels = ShareSourcePickerModel;
</script>

<svelte:window onkeydown={(event) => model.sheet.press(event)} />

<div class="share-source-layer" role="dialog" aria-label={labels.label} aria-modal="true">
    <form class="share-source-picker" {@attach model.sheet.hold(false)} onsubmit={(event) => model.sheet.submit(event)}>
        <header>
            <SymbolIcon name={labels.permission.symbol} size={18} />
            <div class="share-source-labels">
                <strong>{model.title}</strong>
                <span>{labels.permission.requestTitle}</span>
            </div>
            <button
                type="button"
                class="share-source-cancel"
                data-autofocus
                aria-label={labels.cancelLabel}
                title={labels.cancelLabel}
                onclick={() => model.cancel()}
            >
                <SymbolIcon name="xmark" size={14} />
            </button>
        </header>
        <div class="share-source-tabs" role="group" aria-label={labels.tabsLabel}>
            {#each model.tabs as tab (tab.pageId)}
                <button
                    type="button"
                    class="share-source-tab"
                    aria-pressed={model.isSelected(tab)}
                    onclick={() => model.select(tab)}
                >
                    {#if tab.icon}
                        <img alt="" width="16" height="16" {@attach (image) => tab.drawIcon(image)} />
                    {:else}
                        <SymbolIcon name="globe" size={16} />
                    {/if}
                    <span class="share-source-labels">
                        <span>{tab.title}</span>
                        {#if tab.detail}<small>{tab.detail}</small>{/if}
                    </span>
                    {#if model.isSelected(tab)}<SymbolIcon name="checkmark" size={14} />{/if}
                </button>
            {/each}
        </div>
        {#if model.asksAudio}
            <label class="share-source-audio">
                <input type="checkbox" bind:checked={model.sharesAudio} />
                {labels.audioLabel}
            </label>
        {/if}
        <footer>
            <button type="button" class="sheet-button" onclick={() => model.sheet.second()}>
                {labels.windowsLabel}
            </button>
            <button type="submit" class="sheet-button primary" disabled={!model.canShareTab}>
                {labels.confirmLabel}
            </button>
        </footer>
    </form>
</div>

<style>
    .share-source-layer {
        position: absolute;
        inset: 0;
        z-index: 4;
        display: grid;
        justify-items: center;
        align-items: start;
        pointer-events: auto;
        -webkit-app-region: initial;
        padding: 12px;
    }

    .share-source-picker {
        display: grid;
        gap: 12px;
        width: min(100%, 330px);
        max-height: 100%;
        overflow: auto;
        padding: 12px;
        border: 1px solid var(--prompt-border);
        border-radius: var(--ohm-radius-panel);
        background: var(--prompt-surface);
        color: var(--prompt-ink);
        box-shadow: 0 0 0 1px var(--flyout-edge);
        font-size: 13px;
    }

    header,
    footer,
    .share-source-tab,
    .share-source-audio {
        display: flex;
        align-items: center;
        gap: 8px;
    }

    header {
        align-items: start;
    }

    .share-source-labels {
        flex: 1;
        display: grid;
        min-width: 0;
        gap: 2px;
    }

    .share-source-labels > span,
    small {
        overflow: hidden;
        text-overflow: ellipsis;
        white-space: nowrap;
    }

    header span,
    small {
        color: var(--prompt-ink-secondary);
    }

    .share-source-tabs {
        display: grid;
        gap: 2px;
        max-height: 180px;
        overflow-y: auto;
    }

    .share-source-tab,
    .share-source-cancel {
        background: transparent;
        color: inherit;
        border: 0;
        border-radius: var(--ohm-radius-control);
        padding: 6px;
        text-align: start;
    }

    .share-source-tab:hover,
    .share-source-cancel:hover,
    .share-source-tab[aria-pressed="true"] {
        background: var(--site-tile-hover);
    }

    .share-source-tab:active,
    .share-source-cancel:active {
        background: color-mix(in srgb, var(--site-tile-hover), var(--prompt-ink) 6%);
    }

    button,
    input {
        -webkit-app-region: no-drag;
    }

    footer > button {
        flex: 1;
    }

    footer > button:not(.primary) {
        background: var(--site-tile-hover);
        color: var(--prompt-ink);
    }
</style>
