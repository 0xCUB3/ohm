<script lang="ts">
    import { TabEqualizerModel } from "./TabEqualizerModel.svelte";
    import type { TabStatusPresentation } from "./TabStatusPresentation.svelte";

    /**
     * Bars across a tab that follow the sound its page plays, as the Mac's
     * `BrowserTabEqualizer`, in the site's colour, under the tab's content
     * (`TabEqualizerModel`).
     */
    let { status, prominent = false }: { status: TabStatusPresentation; prominent?: boolean } = $props();

    const model = new TabEqualizerModel({
        get status() {
            return status;
        },
    });
</script>

<span class={["tab-equalizer", prominent && "prominent"]} style:--bar-color={model.color} aria-hidden="true">
    {#each TabEqualizerModel.bars as index (index)}
        <span class="bar" {@attach (bar) => model.attach(bar, index)}></span>
    {/each}
</span>

<style>
    .tab-equalizer.tab-equalizer {
        position: absolute;
        inset: 0;
        z-index: 0;
        display: flex;
        align-items: flex-end;
        overflow: hidden;
        border-radius: inherit;
        opacity: var(--ohm-opacity-status-surface);
        pointer-events: none;
    }

    .tab-equalizer.prominent {
        opacity: var(--ohm-opacity-prominent-status-surface);
    }

    .bar {
        flex: 1 1 0;
        height: 100%;
        background: var(--bar-color);
        transform-origin: bottom;
    }
</style>
