<script lang="ts">
    import { untrack } from "svelte";

    import type { DeveloperPageModel } from "./DeveloperPageModel.svelte";
    import { RegionSelection } from "./RegionSelection.svelte";

    let { page }: { page: DeveloperPageModel } = $props();
    const instructionId = $props.id();
    const model = new RegionSelection(untrack(() => page));
</script>

<div
    class="capture-region"
    role="dialog"
    aria-label={RegionSelection.label}
    aria-describedby={instructionId}
    tabindex="-1"
    bind:this={model.overlay}
    onkeydown={(event) => model.keyDown(event)}
    onpointerdown={(event) => model.begin(event)}
    onpointermove={(event) => model.move(event)}
    onpointerup={(event) => model.finish(event)}
    onpointercancel={() => model.reset()}
    onlostpointercapture={() => model.reset()}
>
    {#if model.selection}
        <div
            class="capture-selection"
            style:left="{model.selection.x}px"
            style:top="{model.selection.y}px"
            style:width="{model.selection.width}px"
            style:height="{model.selection.height}px"
        ></div>
    {:else}
        <div class="capture-shade"></div>
    {/if}
    <div class="capture-instruction" id={instructionId}>{RegionSelection.instruction}</div>
</div>

<style>
    .capture-region {
        position: absolute;
        inset: 0;
        z-index: 3;
        cursor: crosshair;
        touch-action: none;
        overflow: hidden;
        outline: none;
        -webkit-app-region: no-drag;
    }

    .capture-shade {
        position: absolute;
        inset: 0;
        background: rgb(0 0 0 / 46%);
        pointer-events: none;
    }

    .capture-selection {
        position: absolute;
        border: 1.5px dashed white;
        border-radius: var(--ohm-radius-control);
        box-shadow: 0 0 0 100vmax rgb(0 0 0 / 46%);
        pointer-events: none;
    }

    .capture-instruction {
        position: absolute;
        inset-inline: 0;
        bottom: var(--ohm-space-large);
        width: max-content;
        max-width: 100%;
        margin-inline: auto;
        padding: var(--ohm-space-small) var(--ohm-space-medium);
        border-radius: var(--ohm-radius-pill);
        color: var(--ohm-display-ink);
        background: var(--ohm-flyout);
        font: var(--ohm-type-metadata);
        pointer-events: none;
    }
</style>
