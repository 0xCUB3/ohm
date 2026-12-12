<script lang="ts">
    import type { SpaceBranding, SpacePaint } from "@ohm/contracts";

    import FillDefinition from "../../spaces/FillDefinition.svelte";
    import { BannerAppearance } from "./BannerAppearance.svelte";
    import Grain from "./Grain.svelte";

    /**
     * The Space's sidebar field at `width` by `height`, as its banner draws it,
     * in the colors the core draws the look in (`paint`) under its readability
     * `fade`.
     */
    let {
        branding,
        paint,
        fade: shownFade,
        width,
        height,
    }: { branding: SpaceBranding; paint: SpacePaint; fade?: number; width: number; height: number } = $props();

    const uid = $props.id();
    const appearance = new BannerAppearance(uid);
    const fieldOpacity = $derived(appearance.fieldOpacity(branding));
    const fade = $derived(appearance.fade(branding, shownFade));
    const grain = $derived(appearance.grainOpacity(branding));
    const field = $derived(appearance.field(branding, paint, width, height));
</script>

<div class="space-banner-window"></div>
<svg class="space-banner-field" {width} {height} viewBox="0 0 {width} {height}" style:opacity={fieldOpacity}>
    {#if field.definitions.length > 0}
        <defs>
            {#each field.definitions as definition (definition.id)}
                <FillDefinition {definition} />
            {/each}
        </defs>
    {/if}
    {#each field.rects as rect, index (index)}
        <rect
            x={rect.x}
            y={rect.y}
            width={rect.width}
            height={rect.height}
            fill={rect.fill}
            fill-opacity={rect.fillOpacity}
        />
    {/each}
    {#each field.polygons as polygon, index (index)}
        <polygon points={polygon.points} fill={polygon.fill} fill-opacity={polygon.fillOpacity} />
    {/each}
</svg>
{#if fade > 0}<div class="space-banner-fade" style:opacity={fade}></div>{/if}
{#if branding.textureStrength > 0}<Grain {width} {height} opacity={grain} />{/if}
