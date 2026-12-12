<script lang="ts">
    import type { Snippet } from "svelte";

    import type { ShellTransport } from "@ohm/core-client";

    import WindowControls from "./WindowControls.svelte";

    /**
     * The window's title bar where Windows draws windows: the system's title bar
     * is the interface's, so the strip across the top moves the window, leads
     * with what opens the window's application menu, holds the page's navigation
     * over the sidebar, and ends in the window's buttons at the top right, flush
     * with the corner as every Windows window's are.
     */
    let { shell, leading, children }: { shell: ShellTransport; leading?: Snippet; children?: Snippet } = $props();
</script>

<header class="title-bar">
    {#if leading}<div class="title-bar-leading">{@render leading()}</div>{/if}
    <div class="title-bar-navigation">
        {@render children?.()}
    </div>
    <span class="title-bar-drag"></span>
    <WindowControls {shell} />
</header>
