<script lang="ts">
    import type { Snippet } from "svelte";

    import { FitsLayout } from "./FitsLayout.svelte";

    /**
     * SwiftUI's ViewThatFits over a row and a stack: the row where it fits on
     * one line, the stack where it doesn't, decided again as the room changes.
     * An unseen copy of the row, at its own width, says how much it needs.
     */
    let { wide, narrow }: { wide: Snippet; narrow: Snippet } = $props();

    const layout = new FitsLayout();
</script>

<div class="guide-fits" {@attach (element) => layout.attachRoom(element)}>
    {#if layout.fits}
        <div class="guide-actions row">{@render wide()}</div>
    {:else}
        <div class="guide-actions stack">{@render narrow()}</div>
    {/if}
    <div
        class="guide-actions row guide-fits-probe"
        aria-hidden="true"
        inert
        {@attach (element) => layout.attachProbe(element)}
    >
        {@render wide()}
    </div>
</div>
