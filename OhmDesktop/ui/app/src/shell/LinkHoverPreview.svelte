<script lang="ts">
    import { WindowChromeLabel } from "@ohm/contracts";

    import type { LinkHoverSnapshot } from "./WindowLinkHover.svelte";

    /**
     * Where a link the pointer rests on leads, at the bottom-left corner of the
     * page on Ohm's floating flyout surface, matching `BrowserLinkHoverPreview`:
     * one middle-truncated line after 1 s, expanding up to four tail-truncated
     * lines 0.8 s later.
     */
    let { hover }: { hover: LinkHoverSnapshot | null } = $props();
</script>

{#if hover}
    <div
        class="link-hover-preview"
        class:expanded={hover.expanded}
        role="status"
        aria-label={WindowChromeLabel.linkDestination.text}
        data-testid="browser-link-hover-preview"
    >
        {#if hover.expanded}
            <span class="link-hover-text expanded">{hover.destination.text}</span>
        {:else}
            <span class="link-hover-text collapsed">
                <span class="link-hover-head">{hover.destination.head}</span><span class="link-hover-tail">
                    {hover.destination.tail}
                </span>
            </span>
        {/if}
    </div>
{/if}
