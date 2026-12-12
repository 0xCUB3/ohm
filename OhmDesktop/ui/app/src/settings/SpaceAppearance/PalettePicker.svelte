<script lang="ts">
    import type { DrawnFill } from "@ohm/contracts";

    import FillDefinition from "../../spaces/FillDefinition.svelte";
    import { SvgFillPaint } from "../../spaces/SvgFillPaint";
    import FillDot from "./FillDot.svelte";
    import type { LookEditor } from "./LookEditor.svelte";

    /**
     * BrowserSpacePalettePicker: the core's palettes as cards (`LookTiles`), the
     * one the look wears selected (`LookChoices`); choosing one applies it.
     */
    let { editor, className = "" }: { editor: LookEditor; className?: string } = $props();

    const uid = $props.id();
</script>

<!-- BrowserSpacePalettePicker's swatch: the Background across the tile, the Accent's dot where the icon sits. -->
{#snippet paletteSwatch(id: string, background: DrawnFill, accent: DrawnFill)}
    {@const painted = new SvgFillPaint(background, id, { x: 0, y: 0, width: 100, height: 24 })}
    <span class="space-palette-swatch">
        <svg width="100%" height="24" viewBox="0 0 100 24" preserveAspectRatio="none" aria-hidden="true">
            <defs>
                {#if painted.definition}<FillDefinition definition={painted.definition} />{/if}
            </defs>
            <rect width="100" height="24" fill={painted.paint} />
        </svg>
        <span class="space-palette-accent"><FillDot fill={accent} size={10} /></span>
    </span>
{/snippet}

<div class={`space-palettes ${className}`} role="group" aria-label="Palettes" data-testid="space-palettes">
    {#each editor.tiles.palettes as tile (tile.palette.name)}
        {@const worn = editor.choices?.wornPalette === tile.palette}
        <button
            type="button"
            class={["forge-card space-palette", worn && "selected"]}
            aria-label={tile.palette.title}
            aria-pressed={worn}
            title={tile.palette.title}
            data-testid={`space-palette-${tile.palette.name}`}
            onclick={() => editor.choosePalette(tile.palette)}
        >
            {@render paletteSwatch(`palette-${uid}-${tile.palette.name}`, tile.background, tile.accent)}
            <span class="space-palette-title">{tile.palette.title}</span>
        </button>
    {/each}
</div>
