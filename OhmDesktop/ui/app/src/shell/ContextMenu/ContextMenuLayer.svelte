<script lang="ts">
    import { Presence } from "../../animation/Presence";
    import { Portal } from "../../Portal";
    import type { MenuLayer } from "./MenuLayer.svelte";

    /** The window's menus (`MenuLayer`): the layer that takes every press while one shows, and its panels. */
    let { layer }: { layer: MenuLayer } = $props();
</script>

{#if layer.isOpen}
    <div
        class="context-menu-layer"
        bind:this={layer.element}
        role="presentation"
        {@attach Portal.to(() => layer.host())}
        onpointerdown={(event) => layer.pressOutside(event)}
        oncontextmenu={(event) => event.preventDefault()}
    >
        {#each layer.panels as panel (panel.key)}
            <div
                class={["context-menu", panel.showsChecks && "checks"]}
                role="menu"
                id={panel.elementId}
                aria-label={panel.labelledBy ? undefined : layer.label}
                aria-labelledby={panel.labelledBy}
                tabindex="-1"
                aria-activedescendant={panel.activeRowId}
                onpointerleave={() => panel.leave()}
                onpointermove={(event) => panel.track(event)}
                {@attach layer.place(panel)}
                transition:Presence.surface|global={panel.presence}
            >
                {#each panel.lines as line, index (index)}
                    <line.view.component {...line.view.props} {panel} {index} />
                {/each}
            </div>
        {/each}
    </div>
{/if}
