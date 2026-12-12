<script lang="ts">
    import TabEqualizer from "./TabEqualizer.svelte";
    import type { TabStatusPresentation } from "./TabStatusPresentation.svelte";

    /**
     * How a tab's statuses dress the whole tab, as the Mac's
     * `BrowserTabStatusSurfaces`: bars that follow its sound, and an outline
     * in the tint of the mark that draws it, over the tab's fill and under its
     * content. A pinned tile draws its bars more strongly than a row.
     */
    let { status, prominent = false }: { status: TabStatusPresentation; prominent?: boolean } = $props();
</script>

{#if status.drawsEqualizer}
    <TabEqualizer {status} {prominent} />
{/if}
{#if status.outline}
    <span class="tab-status-outline" style:--status-tint={status.outline} aria-hidden="true"></span>
{/if}

<style>
    .tab-status-outline.tab-status-outline {
        position: absolute;
        inset: 0;
        z-index: 0;
        border: 1.5px solid var(--status-tint);
        border-radius: inherit;
        pointer-events: none;
    }
</style>
