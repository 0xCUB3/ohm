<script lang="ts">
    import { untrack } from "svelte";

    import { PaletteLabel } from "@ohm/contracts";

    import type { PaletteListView, PaletteProps } from "./PaletteListView";
    import type { PaletteResultArea } from "./PaletteResultArea";
    import { PaletteResultListModel } from "./PaletteResultListModel.svelte";
    import Row from "./Row.svelte";

    /** Shows the core's groups and lets the keyboard scroll the current selection. */
    let props: PaletteProps & {
        size: PaletteResultArea;
        list: PaletteListView;
    } = $props();

    const results = new PaletteResultListModel(untrack(() => props));
    const { move } = PaletteResultListModel;
</script>

{#snippet rows(items: typeof props.model.rows)}
    {#each items as row (row.id)}
        <div role="presentation" animate:move>
            <Row model={props.model} {row} bindings={props.bindings} tabs={props.tabs} list={props.list} />
        </div>
    {/each}
{/snippet}

<div class="spoken-status" role="status" aria-live="polite">{props.list.announcement}</div>

<div
    class="palette-results"
    bind:this={results.element}
    id={props.list.id}
    role="listbox"
    aria-label={PaletteLabel.resultsTitle.text}
    style:height={props.size.height ?? results.height}
    style:max-height={props.size.maxHeight}
>
    <div class="palette-results-content" bind:this={results.contents}>
        {#each props.model.groups as group (group.section.tag)}
            {#if group.rows.length > 0}
                <div
                    class="palette-group"
                    role={group.section.title ? "group" : "presentation"}
                    aria-label={group.section.title ?? undefined}
                >
                    {#if group.section.title}
                        <div class="palette-group-title" aria-hidden="true">{group.section.title}</div>
                    {/if}
                    {@render rows(group.rows)}
                </div>
            {/if}
        {/each}
    </div>
</div>
