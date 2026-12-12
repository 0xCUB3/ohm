<script lang="ts">
    import { untrack } from "svelte";

    import type { Timing } from "../animation/MotionTypes";
    import { Presence } from "../animation/Presence";
    import type { ColumnPlacement } from "./ColumnPlacement.svelte";
    import { RowMotion } from "./RowMotion";
    import type { SplitDividerDraft } from "./SplitDividerDraft.svelte";
    import { SplitDividerModel } from "./SplitDividerModel.svelte";

    /**
     * BrowserSplitCardResizeHandle: the gap between two cards, which overhangs
     * each by a little so it is comfortable to take without covering either,
     * with a capsule that stays visible at rest. A drag measures the pointer's
     * whole travel from where it began, and arrow keys step it as a complete
     * resize each.
     */
    let {
        entryKey,
        placement,
        index,
        interactive,
        shows,
        draft,
        transition,
    }: {
        entryKey: string;
        placement: ColumnPlacement;
        index: number;
        interactive: boolean;
        shows: boolean;
        draft: SplitDividerDraft;
        transition: Timing;
    } = $props();

    const model = new SplitDividerModel(
        untrack(() => draft),
        {
            get index() {
                return index;
            },
            get interactive() {
                return interactive;
            },
            get transition() {
                return transition;
            },
        },
    );
</script>

<div
    class="split-divider"
    data-column-entry={entryKey}
    {@attach (element) => placement.attach(element)}
    in:Presence.transition={{ pose: { opacity: 0 }, timing: transition }}
    out:RowMotion.liftOut={model.leaving()}
>
    {#if shows}
        <!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
        <div
            class={["split-divider-handle", model.active && "active"]}
            style:width="{model.handleHitWidth}px"
            style:left="{model.handleLeft}px"
            role="separator"
            aria-orientation="vertical"
            aria-label={model.label}
            aria-valuetext={model.valueText}
            tabindex={interactive ? 0 : -1}
            onpointerdown={(event) => model.begin(event)}
            onpointermove={(event) => model.move(event)}
            onpointerup={(event) => model.release(event)}
            onpointercancel={(event) => model.cancel(event)}
            onlostpointercapture={(event) => model.cancel(event)}
            onkeydown={(event) => model.step(event)}
        >
            <span class="split-divider-indicator" aria-hidden="true"></span>
        </div>
    {/if}
</div>
