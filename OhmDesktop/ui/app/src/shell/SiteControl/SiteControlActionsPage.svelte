<script lang="ts">
    import { SiteControlLabel, type SiteControlsContent } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import SiteControlActionTiles from "./SiteControlActionTiles.svelte";
    import type { SiteControlPanelModel } from "./SiteControlPanelModel.svelte";
    import SiteControlRow from "./SiteControlRow.svelte";

    let { model, content }: { model: SiteControlPanelModel; content: SiteControlsContent } = $props();
    const strip = $derived(model.strip);
    const sections = $derived(
        model.editing ? content.navigation.actionList.editor : content.navigation.actionList.more,
    );
</script>

{#if model.editing}
    <SiteControlActionTiles {model} target={content.target} />
    <p class="hint">{SiteControlLabel.editActionsHint.text}</p>
{/if}
<div class="site-control-scroll">
    {#each sections as section (section.group)}
        <section aria-label={section.group.title}>
            <h3>{section.group.title}</h3>
            {#each section.actions as item (item.action)}
                {#if model.editing}
                    {@const rank = strip.rank(item.action)}
                    <div class="choice">
                        <button
                            type="button"
                            class="choice-row"
                            aria-label={strip.choiceName(item, rank)}
                            onpointerdown={(event) => strip.begin(event, item)}
                            onclick={(event) => strip.replace(item.action, event)}
                        >
                            <SymbolIcon name={item.symbol} role={glyphs.row} />
                            <span>{item.title}</span>
                            {#if rank}<span aria-hidden="true">{rank}</span>{:else}
                                <SymbolIcon name="plus" role={glyphs.badge} />
                            {/if}
                        </button>
                        {#if rank && strip.canRemove}
                            <button
                                type="button"
                                class="remove"
                                aria-label={SiteControlLabel.removeAction.text.replace("%@", item.title)}
                                onclick={() => strip.remove(item.action)}
                            >
                                <SymbolIcon name="minus.circle" role={glyphs.row} />
                            </button>
                        {/if}
                    </div>
                {:else}
                    <SiteControlRow
                        title={item.title}
                        symbol={item.symbol}
                        value={strip.keys(item)}
                        inactive={!item.isAvailable}
                        onClick={() => model.actions.press(item, content.target)}
                    />
                {/if}
            {/each}
        </section>
    {/each}
    {#if model.editing}
        <SiteControlRow
            title={SiteControlLabel.resetActions.text}
            symbol="arrow.uturn.backward"
            onClick={() => strip.reset()}
        />
        <p class="hint">{SiteControlLabel.savedOnDevice.text}</p>
    {/if}
</div>

<style>
    section {
        padding-block: var(--ohm-space-extraSmall);
    }

    h3,
    .hint {
        margin: 0;
        color: var(--prompt-ink-secondary);
        font: var(--ohm-type-metadata);
    }

    h3 {
        padding-inline: var(--ohm-space-extraSmall);
        text-transform: uppercase;
    }

    .choice {
        display: flex;
    }

    .choice-row,
    .remove {
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
        padding: var(--ohm-space-extraSmall);
        border-radius: var(--ohm-radius-compact);
        min-height: var(--ohm-layout-site-controls-row-height);
        text-align: start;
        font: var(--ohm-type-note);
    }

    .choice-row {
        flex: 1;
        touch-action: none;
    }

    .choice-row span:first-of-type {
        flex: 1;
    }

    .choice-row:hover,
    .remove:hover {
        background: var(--site-tile-hover);
    }
</style>
