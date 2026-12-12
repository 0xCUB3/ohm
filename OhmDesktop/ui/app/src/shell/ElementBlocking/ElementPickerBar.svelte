<script lang="ts">
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { ElementPicker } from "./ElementPicker.svelte";
    import { ElementPickerKeys } from "./ElementPickerKeys";

    /**
     * The bar a page shows while the person picks an element to block, as the
     * Mac's `BrowserElementPickerBar` floats it over the page: what they
     * picked, as the rule that blocks it names it, or what to do before they
     * pick, then Widen, Narrow, Cancel and Block, in Ohm blue.
     */
    let { picker }: { picker: ElementPicker } = $props();

    const keys = $derived(new ElementPickerKeys(picker));
</script>

<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
<div
    class="find-bar picker-bar"
    role="region"
    aria-label="Block Element"
    data-testid="element-picker-bar"
    onkeydown={(event) => keys.keyDown(event)}
>
    {#if picker.selector}
        <div class="selector" data-testid="element-picker-selector">{picker.selector}</div>
    {:else}
        <div class="hint">{picker.hint}</div>
    {/if}
    <div class="controls">
        <button
            type="button"
            class="find-control icon"
            title="Choose the Element Around It"
            aria-label="Choose the Element Around It"
            disabled={!picker.canWiden}
            onclick={() => picker.widen()}
        >
            <SymbolIcon name="arrow.up.left.and.arrow.down.right" size={13} />
        </button>
        <button
            type="button"
            class="find-control icon"
            title="Choose the Element Inside"
            aria-label="Choose the Element Inside"
            disabled={!picker.canNarrow}
            onclick={() => picker.narrow()}
        >
            <SymbolIcon name="arrow.down.right.and.arrow.up.left" size={13} />
        </button>
        <span class="spacer"></span>
        <button type="button" class="setup-button secondary" onclick={() => picker.cancel()}>Cancel</button>
        <button type="button" class="setup-button primary" disabled={!picker.selector} onclick={() => picker.block()}>
            Block
        </button>
    </div>
</div>

<style>
    .picker-bar {
        top: auto;
        right: auto;
        bottom: var(--ohm-space-large);
        left: 50%;
        translate: -50% 0;
        flex-direction: column;
        align-items: stretch;
        gap: var(--ohm-space-medium);
        width: min(460px, calc(100% - 2 * var(--ohm-space-large)));
        height: auto;
        padding: var(--ohm-space-large);
        border-radius: var(--ohm-radius-panel);
    }

    .selector,
    .hint {
        display: -webkit-box;
        -webkit-box-orient: vertical;
        -webkit-line-clamp: 4;
        line-clamp: 4;
        overflow: hidden;
        overflow-wrap: anywhere;
    }

    .selector {
        font-family: "Cascadia Mono", Consolas, ui-monospace, monospace;
        user-select: text;
    }

    .hint {
        color: var(--find-secondary);
    }

    .controls {
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
    }

    .icon {
        width: 24px;
    }

    .spacer {
        flex: 1;
        min-width: var(--ohm-space-small);
    }
</style>
