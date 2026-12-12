<script lang="ts">
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import { InfoBarStackModel } from "./InfoBarStackModel.svelte";
    import type { WindowInfoBars } from "./WindowInfoBars.svelte";

    /** The engine's bars over one page, as the Mac's `BrowserEngineInfoBarStack` (`InfoBarStackModel`). */
    let { bars, pageId }: { bars: WindowInfoBars; pageId: string } = $props();

    const model = new InfoBarStackModel({
        get bars() {
            return bars;
        },
        get pageId() {
            return pageId;
        },
    });
</script>

<div class="info-bars">
    {#each model.shown as bar (bar.infoBarId)}
        <div class="info-bar-slot" animate:InfoBarStackModel.reflow>
            <div class="info-bar engine-info-bar" role="status" data-testid="engine-info-bar" transition:model.fromTop>
                <SymbolIcon name="info.circle" size={glyphs.toolbar.size} class="info-mark" />
                <span class="message">{bar.message}</span>
                {#if bar.cancelLabel}
                    <button type="button" class="bar-button" onclick={() => model.cancel(bar)}>
                        {bar.cancelLabel}
                    </button>
                {/if}
                {#if bar.acceptLabel}
                    <button type="button" class="bar-button prominent" onclick={() => model.accept(bar)}>
                        {bar.acceptLabel}
                    </button>
                {/if}
                {#if bar.minimizable}
                    <button
                        type="button"
                        class="glyph-button"
                        title={model.minimizeHint}
                        aria-label={model.minimizeLabel}
                        onclick={() => model.minimize(bar)}
                    >
                        <SymbolIcon name="chevron.up" size={glyphs.compactControl.size} strokeWidth={2} />
                    </button>
                {/if}
                {#if bar.closeable}
                    <button
                        type="button"
                        class="glyph-button"
                        aria-label={model.dismissLabel}
                        onclick={() => model.dismiss(bar)}
                    >
                        <SymbolIcon name="xmark" size={glyphs.menuAccessory.size} strokeWidth={2} />
                    </button>
                {/if}
            </div>
        </div>
    {/each}
</div>

<style>
    .info-bars {
        position: absolute;
        inset: 0 0 auto;
        display: flex;
        flex-direction: column;
        align-items: center;
        gap: var(--ohm-space-small);
        padding: var(--ohm-space-medium);
        pointer-events: none;
    }

    .info-bar-slot {
        position: relative;
        width: 100%;
        max-width: var(--ohm-layout-info-bar-width);
    }

    .info-bar {
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
        width: 100%;
        box-sizing: border-box;
        padding: var(--ohm-layout-info-bar-block-padding) var(--ohm-layout-feedback-inline-padding);
        border-radius: var(--ohm-radius-card);
        border: 0.5px solid var(--flyout-edge);
        background: var(--prompt-surface);
        box-shadow: var(--ohm-elevation-panel);
        color: var(--prompt-ink);
        font: var(--ohm-type-body);
        pointer-events: auto;
        -webkit-app-region: no-drag;
    }

    .info-bar :global(.info-mark) {
        flex: none;
        color: var(--prompt-ink-secondary);
    }

    .message {
        flex: 1 1 auto;
        display: -webkit-box;
        overflow: hidden;
        -webkit-line-clamp: 3;
        line-clamp: 3;
        -webkit-box-orient: vertical;
    }

    .bar-button {
        flex: none;
        height: 22px;
        padding: 0 10px;
        border-radius: 6px;
        background: color-mix(in srgb, var(--prompt-ink) 10%, transparent);
        color: var(--prompt-ink);
        font: inherit;
    }

    .bar-button.prominent {
        background: rgb(var(--ohm-accent-light));
        color: rgb(255 255 255);
    }

    .bar-button:hover,
    .glyph-button:hover {
        filter: brightness(1.12);
    }

    .bar-button:active,
    .glyph-button:active {
        filter: brightness(0.92);
    }

    .glyph-button {
        flex: none;
        display: grid;
        place-items: center;
        width: var(--ohm-layout-info-bar-control-size);
        height: var(--ohm-layout-info-bar-control-size);
        border-radius: var(--ohm-radius-control);
        color: var(--prompt-ink-secondary);
    }

    .glyph-button:hover {
        background: var(--site-tile-hover);
    }
</style>
