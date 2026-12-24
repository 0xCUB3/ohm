<script lang="ts">
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { ElementPicker } from "./ElementPicker.svelte";
    import { ElementPickerKeys } from "./ElementPickerKeys";

    /**
     * The bar a page shows while the person hides things in it, as the Mac's
     * `BrowserElementPickerBar` floats it over the page: what to do, or how
     * much they hid, then Undo and Redo, and Cancel and Done.
     */
    let { picker }: { picker: ElementPicker } = $props();

    const keys = $derived(new ElementPickerKeys(picker));
</script>

<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
<div
    class="find-bar picker-bar"
    role="region"
    aria-label="Hide Elements"
    data-testid="element-picker-bar"
    onkeydown={(event) => keys.keyDown(event)}
>
    <div class="message">
        <strong data-testid="element-picker-title">{picker.title}</strong>
        <span class="hint">{picker.hint}</span>
    </div>
    <div class="controls">
        <button
            type="button"
            class="find-control icon"
            title="Undo"
            aria-label="Undo"
            disabled={!picker.canUndo}
            onclick={() => picker.undo()}
        >
            <SymbolIcon name="arrow.uturn.backward" size={13} />
        </button>
        <button
            type="button"
            class="find-control icon"
            title="Redo"
            aria-label="Redo"
            disabled={!picker.canRedo}
            onclick={() => picker.redo()}
        >
            <SymbolIcon name="arrow.uturn.forward" size={13} />
        </button>
        <span class="spacer"></span>
        <button type="button" class="setup-button secondary" onclick={() => picker.revert()}>Cancel</button>
        <button type="button" class="setup-button primary" onclick={() => picker.finish()}>Done</button>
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
        width: min(320px, calc(100% - 2 * var(--ohm-space-large)));
        height: auto;
        padding: var(--ohm-space-large);
        border-radius: var(--ohm-radius-panel);
    }

    .message {
        display: flex;
        flex-direction: column;
        align-items: center;
        text-align: center;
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
