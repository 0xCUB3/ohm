<script lang="ts">
    import { SidebarChromeLabel } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { ChromeButtonPress } from "./ChromeButtonPress";
    import { SidebarScrollAffordanceModel } from "./SidebarScrollAffordanceModel.svelte";

    /**
     * SidebarScrollAffordance on a pointer shell: a button at the foot of
     * the list advances most of a page while the list rests with rows below it.
     * A lift in flight hides the button.
     */
    let { dragging }: { dragging: boolean } = $props();

    const affordance = new SidebarScrollAffordanceModel();
    const showsBubble = $derived(affordance.showsBubble(dragging));
</script>

<div bind:this={affordance.layer} class="sidebar-scroll-affordance" aria-hidden={!showsBubble || undefined}>
    <button
        type="button"
        class={`sidebar-more-tabs${showsBubble ? " shows" : ""}`}
        aria-label={SidebarChromeLabel.showMoreTabs.text}
        data-testid="sidebar-more-tabs"
        tabindex={showsBubble ? 0 : -1}
        {@attach ChromeButtonPress.surface}
        onclick={() => affordance.scrollDown()}
    >
        <span class="sidebar-more-tabs-bubble"><SymbolIcon name="arrow.down" size={11} strokeWidth={2.5} /></span>
    </button>
</div>
