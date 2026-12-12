<script lang="ts">
    import { SpacePager } from "../SpacePager";
    import PlaceProvider from "./PlaceProvider.svelte";
    import { SpaceContentStripModel, type SpaceContentStripProps } from "./SpaceContentStripModel.svelte";

    const props: SpaceContentStripProps = $props();
    const model = new SpaceContentStripModel(
        {
            get current() {
                return props;
            },
        },
        SpacePager.shared,
    );
</script>

<div class={["space-content", model.moving && "moving"]}>
    {#each model.shown as space (space.id)}
        {@const live = model.isLive(space)}
        <!-- Each card wears its own Space's look, a Start Page's palette among it. -->
        <div
            {@attach model.card(space.id)}
            class={model.classesOf(space, live)}
            data-space-content={space.id}
            inert={model.isInert(live)}
            aria-hidden={!live || undefined}
        >
            <PlaceProvider id={space.id} waits={model.waits(space, live)}>
                {@render props.render(space, live)}
            </PlaceProvider>
        </div>
    {/each}
    {@render props.toolbar?.()}
    <div class="space-content-overlay">{@render props.children?.()}</div>
</div>
