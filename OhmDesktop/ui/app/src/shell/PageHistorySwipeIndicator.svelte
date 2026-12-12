<script lang="ts">
    import SymbolIcon from "../SymbolIcon.svelte";
    import type { PageHistorySwipeFeedback } from "./PageHistorySwipes.svelte";

    let { feedback }: { feedback: PageHistorySwipeFeedback } = $props();
</script>

<span class="history-swipe" class:forward={feedback.forward} style:--progress={feedback.progress} aria-hidden="true">
    <span class="arrow"><SymbolIcon name={feedback.control.symbol} /></span>
</span>

<style>
    .history-swipe {
        --inline-direction: 1;
        --travel-direction: 1;
        position: absolute;
        inset-block-start: 50%;
        inset-inline-start: var(--ohm-space-medium);
        display: grid;
        place-items: center;
        inline-size: var(--ohm-space-section);
        block-size: var(--ohm-space-section);
        border-radius: var(--ohm-radius-pill);
        background: var(--ohm-flyout);
        color: var(--ohm-display-ink);
        box-shadow: var(--ohm-elevation-control);
        opacity: min(1, 4 * var(--progress));
        translate: calc(
                var(--ohm-space-section) * var(--progress) * var(--inline-direction) * var(--travel-direction)
            ) -50%;
        pointer-events: none;
    }

    .history-swipe.forward {
        --travel-direction: -1;
        inset-inline-start: auto;
        inset-inline-end: var(--ohm-space-medium);
    }

    .history-swipe:dir(rtl) {
        --inline-direction: -1;
    }

    .arrow {
        display: grid;
        scale: var(--inline-direction) 1;
    }

    @media (prefers-reduced-motion: reduce) {
        .history-swipe {
            translate: 0 -50%;
        }
    }
</style>
