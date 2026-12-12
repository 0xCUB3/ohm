<script lang="ts">
    import { SpaceOhmIcon } from "../../spaces/SpaceIdentity";
    import { Segmented } from "../controls";
    import type { SpaceAppearanceModel } from "../SpaceAppearance/SpaceAppearanceModel.svelte";
    import ChoiceTile from "./ChoiceTile.svelte";
    import OhmEmblem from "./OhmEmblem.svelte";
    import { OhmStudioModel } from "./OhmStudioModel.svelte";

    /**
     * The Ohm section under More Customization, for a ohm icon: the
     * Mac's step bar, Shape, Field, Band, Emblem, Border and Finish, over the
     * step's gallery of ohms wearing each choice, or for Emblem its source
     * and arrangement (`OhmStudioModel`).
     */
    let { editor }: { editor: SpaceAppearanceModel } = $props();

    const studio = $derived(editor.studio);
    const choices = $derived(studio.choices);
</script>

<section class="settings-group" aria-label="Ohm">
    <div class="settings-group-header forge-step-header">
        <h3>Ohm</h3>
        <div data-testid="space-forge-steps">
            <Segmented
                label="Ohm Studio step"
                value={studio.step}
                choices={studio.steps}
                onChange={(step) => studio.open(step)}
            />
        </div>
    </div>
    <div class="settings-card">
        {#if choices}
            <div class="forge-gallery" data-testid="space-forge-gallery">
                {#each choices as choice (choice.name)}
                    <ChoiceTile title={choice.title} selected={choice.selected} onChoose={() => studio.choose(choice)}>
                        <SpaceOhmIcon
                            branding={choice.tile}
                            paint={studio.tilePaint}
                            size={OhmStudioModel.tileOhm}
                        />
                    </ChoiceTile>
                {/each}
            </div>
        {:else}
            <OhmEmblem {editor} {studio} />
        {/if}
    </div>
</section>
