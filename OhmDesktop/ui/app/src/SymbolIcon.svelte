<script lang="ts">
    import { glyphs } from "@ohm/design";

    import { DrawnSymbol } from "./DrawnSymbols/DrawnSymbol";
    import { symbols } from "./symbols";

    /**
     * An SF Symbol by name, as the core's data names them: the icon mapped to
     * it or a symbol drawn to its own shape. An imported custom icon can name
     * artwork outside the interface's catalog.
     */
    let {
        name,
        role = glyphs.toolbar,
        size = role.size,
        class: className = undefined,
        strokeWidth = role.strokeWidth,
    }: {
        name: string | null | undefined;
        role?: typeof glyphs.toolbar;
        size?: number;
        class?: string;
        strokeWidth?: number;
    } = $props();

    const drawn = $derived(DrawnSymbol.named(name));
    const Icon = $derived(name && Object.hasOwn(symbols, name) ? symbols[name] : undefined);
</script>

{#if drawn}
    <svg
        viewBox="0 0 12 12"
        aria-hidden="true"
        stroke-width={strokeWidth / 2}
        {...drawn.attributes}
        width={size}
        height={size}
        class={className}
        {@attach drawn.draw}
    ></svg>
{:else if Icon}
    <Icon {size} {strokeWidth} class={className} aria-hidden="true" />
{/if}
