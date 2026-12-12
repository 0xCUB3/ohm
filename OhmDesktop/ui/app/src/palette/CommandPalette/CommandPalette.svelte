<script lang="ts">
    import { untrack } from "svelte";

    import { PaletteLabel } from "@ohm/contracts";

    import { SurfaceFocus } from "../../shell/SurfaceFocus";
    import type { PaletteMorph } from "../PaletteMorph.svelte";
    import { PaletteListView, type PaletteProps } from "./PaletteListView";
    import { PaletteOverlay } from "./PaletteOverlay.svelte";
    import ProviderChips from "./ProviderChips.svelte";
    import ResultList from "./ResultList.svelte";
    import SearchField from "./SearchField.svelte";

    /**
     * The command palette over a window, as the Mac's overlay shows it
     * (`PaletteOverlay`): a scrim over the whole window, and the card centered
     * over the page, growing out of the sidebar's address field and shrinking
     * back into it.
     */
    let props: PaletteProps & { readonly morph: PaletteMorph } = $props();
    const listId = $props.id();
    const list = $derived(new PaletteListView(props.model, listId));
    const overlay = new PaletteOverlay(untrack(() => props));
    const leave = overlay.leave;
</script>

<div class="palette-layer" class:dropping={overlay.dropping} out:leave>
    <!-- svelte-ignore a11y_no_static_element_interactions -->
    <div bind:this={overlay.scrim} class="palette-scrim" onmousedown={() => props.model.dismiss()}></div>
    <div class="palette-area" bind:this={overlay.area}>
        {#if overlay.laidOut}
            <div
                bind:this={overlay.card}
                class="palette-card"
                role="dialog"
                aria-modal="true"
                tabindex="-1"
                {@attach SurfaceFocus.hold(true, ".palette-input input")}
                aria-label={PaletteLabel.dialogTitle.text}
                onkeydown={(event) => overlay.keyDown(event)}
                class:dropping={overlay.dropping}
                style:--address-radius={overlay.addressRadius}
                style:height={overlay.cardHeight}
                style:width="{overlay.cardWidth}px"
                style:left={overlay.cardLeft}
                style:margin-top="{overlay.cardTop}px"
            >
                <div bind:this={overlay.glass} class="palette-glass" aria-hidden="true"></div>
                <div bind:this={overlay.reveal} class="palette-reveal">
                    <div bind:this={overlay.contents} class="palette-contents">
                        <SearchField model={props.model} embedded={false} inline={overlay.dropping} {list} />
                        {#if props.model.chips.length > 0}
                            <ProviderChips model={props.model} />
                        {/if}
                        {#if !overlay.dropping || props.model.rows.length > 0}
                            <div class="palette-divider"></div>
                        {/if}
                        <ResultList
                            model={props.model}
                            bindings={props.bindings}
                            tabs={props.tabs}
                            {list}
                            size={overlay.resultArea}
                        />
                    </div>
                </div>
            </div>
        {/if}
    </div>
</div>
