<script lang="ts">
    import type { SetupWalkChip, SetupWalkStep } from "@ohm/contracts";
    import { entranceScale, motion as tokens } from "@ohm/design";

    import { LayoutMotion } from "../animation/LayoutMotion.svelte";
    import { Presence } from "../animation/Presence";
    import { Timed } from "../animation/Timed";
    import type { SetupWindowModel } from "./SetupWindowModel.svelte";

    let {
        chip,
        index,
        paper,
        tilt,
        open,
        colored,
        names,
        selection,
        model,
    }: {
        chip: SetupWalkChip;
        index: number;
        paper: string;
        tilt: number;
        open: boolean;
        colored: boolean;
        names: boolean;
        selection: SetupWalkStep | undefined;
        model: SetupWindowModel;
    } = $props();

    let element: HTMLSpanElement | undefined = $state();
    new LayoutMotion({ element: () => element, track: () => selection, timing: () => tokens.setupChips });
    const nameMotion = $derived(Timed.reducesMotion() ? { duration: 0 } : tokens.setupChips);
    const spring = $derived(Timed.of(tokens.setupChips));
    const feedback = $derived(Timed.of(tokens.setupChipFeedback));
</script>

<span bind:this={element} class="setup-chip-seat" class:open>
    <button
        type="button"
        class={["setup-chip", open && "open", colored && "colored"]}
        aria-label={chip.step.title}
        aria-current={open ? "step" : undefined}
        data-testid="setup-step-{chip.step.name}"
        disabled={model.holdsWalk}
        style:--chip-color="rgb({paper})"
        style:--chip-tilt="{tilt}deg"
        style:--chip-feedback={feedback.transition("transform")}
        style:--chip-background={spring.transition("background-color")}
        style:--chip-shadow={spring.transition("box-shadow")}
        style:--chip-text={spring.transition("color")}
        style:--chip-lift={spring.transition("scale")}
        onclick={() => model.openStep(chip)}
    >
        <span class="setup-chip-number">{String(index + 1).padStart(2, "0")}</span>
        {#if names}
            <span
                class="setup-chip-title"
                transition:Presence.transition={{
                    pose: { scale: entranceScale, opacity: 0 },
                    timing: nameMotion,
                    origin: "left center",
                }}
            >
                {chip.step.title}
            </span>
        {/if}
    </button>
</span>
