<script lang="ts">
    import type { PageFullscreen } from "./PageFullscreen";

    const { fullscreen }: { fullscreen: PageFullscreen } = $props();
</script>

{#if fullscreen.origin}
    <div class="fullscreen-disclosure" role="status">
        <strong>{fullscreen.title}</strong>
        <span class="fullscreen-origin" dir="ltr">{fullscreen.origin}</span>
        <span>{fullscreen.instruction}</span>
    </div>
{/if}

<style>
    .fullscreen-disclosure {
        position: absolute;
        z-index: 20;
        inset-block-start: var(--ohm-space-extraExtraLarge);
        inset-inline: 0;
        display: grid;
        gap: var(--ohm-space-extraExtraSmall);
        inline-size: min(520px, calc(100% - 2 * var(--ohm-space-extraExtraLarge)));
        margin-inline: auto;
        padding: var(--ohm-space-medium) var(--ohm-space-extraLarge);
        border-radius: var(--ohm-radius-panel);
        color-scheme: dark;
        color: var(--paper);
        background: var(--ohm-flyout);
        box-shadow: var(--ohm-elevation-panel);
        font: var(--ohm-type-note);
        text-align: center;
        pointer-events: none;
        user-select: none;
    }

    .fullscreen-disclosure strong {
        font: var(--ohm-type-control-title);
    }

    .fullscreen-origin {
        overflow: hidden;
        text-overflow: ellipsis;
        white-space: nowrap;
    }
</style>
