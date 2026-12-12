<script lang="ts">
    import type { Snippet } from "svelte";

    import { DeckCardModel } from "./DeckCardModel.svelte";

    /**
     * One member's icon in a split's deck (SplitGroupHeader.svelte), standing
     * where the deck puts it and moving there on the collection spring as the
     * deck changes; the focused icon hops as focus reaches it.
     */
    let {
        focused,
        focusedId,
        size,
        style,
        children,
    }: {
        focused: boolean;
        focusedId: string | null;
        /** The icon's size, a fifth of which the hop rises. */
        size: number;
        style: { scale: number; rotate: number; x: number; y: number; zIndex: number };
        children?: Snippet;
    } = $props();

    const model = new DeckCardModel({
        get focused() {
            return focused;
        },
        get focusedId() {
            return focusedId;
        },
        get size() {
            return size;
        },
        get style() {
            return style;
        },
    });
</script>

<span
    class="split-deck-card"
    style:z-index={style.zIndex}
    style:transform-origin="50% 100%"
    {@attach (element) => model.attach(element)}
>
    <span bind:this={model.face} class="split-deck-face">{@render children?.()}</span>
</span>
