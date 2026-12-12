<script lang="ts">
    import { SetupLabel, type SetupWalkChip, type SetupWalkStep } from "@ohm/contracts";

    import SetupChip from "./SetupChip.svelte";
    import { SetupPages } from "./SetupPages";
    import type { SetupWindowModel } from "./SetupWindowModel.svelte";

    /**
     * BrowserSetupStepChips: a numbered paper chip for each step. On the welcome
     * every chip is large, named and colored; in a step's header they are
     * compact, the steps reached colored, the open one named, lifted and a
     * little larger, the ones ahead plain paper. Pressing one opens its step.
     */
    let {
        chips,
        welcome = false,
        underlay = null,
        pages,
        model,
    }: {
        chips: readonly SetupWalkChip[];
        welcome?: boolean;
        underlay?: SetupWalkStep | null;
        pages: SetupPages;
        model: SetupWindowModel;
    } = $props();
    const selection = $derived(chips.find((chip) => (underlay ? chip.step === underlay : chip.isOpen))?.step);
    const tilts = SetupPages.tilts;
</script>

<div class={["setup-chips", welcome ? "welcome" : "compact"]} role="group" aria-label={SetupLabel.steps.text}>
    {#each chips as chip, index (chip.step.name)}
        <!-- The opening page's header is ready beneath the welcome before the sheet shrinks. -->
        {@const open = !welcome && (underlay ? chip.step === underlay : chip.isOpen)}
        {@const colored = welcome || (underlay ? open : chip.isReached)}
        {@const names = welcome || open}
        <SetupChip
            {chip}
            {index}
            {open}
            {colored}
            {names}
            {model}
            selection={welcome ? undefined : selection}
            paper={pages.paper(chip.step)}
            tilt={tilts[index % tilts.length]}
        />
    {/each}
</div>
