<script lang="ts">
    import { SpacePager } from "../../spaces/SpacePager";
    import BannerLayers from "./BannerLayers.svelte";
    import { SpaceBannerModel, type SpaceBannerProps } from "./SpaceBannerModel.svelte";

    const props: SpaceBannerProps = $props();
    const model = new SpaceBannerModel(
        {
            get current() {
                return props;
            },
        },
        SpacePager.shared,
    );
</script>

<div bind:this={model.frame} class="space-banner" aria-hidden="true">
    {#each model.shown as space (space.id)}
        {@const id = space.id}
        <div class="space-banner-layer" {@attach model.layer(id)}>
            {#if model.size}
                <BannerLayers
                    branding={props.paints.lookOf(space)}
                    paint={props.paints.of(space)}
                    fade={props.paints.fadeOf(space)}
                    width={model.size.width}
                    height={model.size.height}
                />
            {/if}
        </div>
    {/each}
</div>
