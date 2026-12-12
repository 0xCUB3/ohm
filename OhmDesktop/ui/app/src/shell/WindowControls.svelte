<script lang="ts">
    import type { ShellTransport } from "@ohm/core-client";

    import { WindowFrameState } from "./WindowFrameState";

    /**
     * The window's minimize, maximize and close buttons, which the interface
     * draws since the title bar is the interface's; a full-screen window has none.
     */
    let {
        shell,
        onClose,
        disablesClose = false,
    }: { shell: ShellTransport; onClose?: () => void; disablesClose?: boolean } = $props();

    const controls = new WindowFrameState(() => shell);
</script>

{#if !controls.frame.fullscreen}
    <div class={`window-controls${controls.frame.active ? "" : " inactive"}`}>
        <button
            class="window-control"
            aria-label={controls.minimizeLabel}
            title={controls.minimizeLabel}
            onclick={() => controls.minimize()}
        >
            {WindowFrameState.glyphs.minimize}
        </button>
        <button
            class="window-control"
            {@attach (button) => controls.followMaximize(button)}
            aria-label={controls.maximizeAriaLabel}
            title={controls.maximizeTitle}
            onclick={() => controls.maximize()}
        >
            {controls.maximizeGlyph}
        </button>
        <button
            class="window-control close"
            aria-label={controls.closeLabel}
            title={controls.closeLabel}
            disabled={disablesClose}
            onclick={onClose ?? (() => controls.requestClose())}
        >
            {WindowFrameState.glyphs.close}
        </button>
    </div>
{/if}
