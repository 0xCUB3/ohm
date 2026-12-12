<script lang="ts">
    import SymbolIcon from "../SymbolIcon.svelte";
    import { ChromeButtonPress } from "./ChromeButtonPress";
    import OhmMark from "./OhmMark.svelte";
    import type { WindowAppMenu } from "./WindowAppMenu.svelte";

    /**
     * Ohm's mark with a chevron at the window's top left, which opens the
     * window's application menu, as Windows apps put theirs where the Mac's
     * menu bar would be.
     */
    let { menu }: { menu: WindowAppMenu } = $props();
</script>

<button
    bind:this={menu.button}
    type="button"
    class="chrome-button app-menu-button"
    aria-label={menu.label}
    aria-haspopup="menu"
    aria-expanded={menu.isOpen}
    title={menu.label}
    onpointerdown={() => menu.pointerDown()}
    onclick={(event) => menu.click(event)}
    onkeydown={(event) => menu.keyDown(event)}
    {@attach ChromeButtonPress.surface}
>
    <OhmMark size={18} />
    <span class="app-menu-chevron" aria-hidden="true">
        <SymbolIcon name="chevron.down" size={11} strokeWidth={2.25} />
    </span>
</button>

<style>
    /* A small chrome button, as wide as the mark and its chevron. */
    .app-menu-button {
        display: inline-flex;
        gap: 5px;
        width: auto;
        padding: 0 7px 0 6px;
    }

    .app-menu-chevron {
        display: grid;
        place-items: center;
    }
</style>
