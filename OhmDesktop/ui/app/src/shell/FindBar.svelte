<script lang="ts">
    import { FindLabel } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { FindBarModel } from "./FindBarModel.svelte";
    import type { PageFindSession } from "./PageFindSession.svelte";

    /**
     * Find in page, as the Mac's BrowserFindBar floats it over the page's top
     * trailing corner: the query, what the search found, the previous and next
     * match, and close.
     */
    let { session }: { session: PageFindSession } = $props();

    const model = new FindBarModel(() => session);
</script>

{#snippet matchStatus()}
    {#if model.matchPosition !== null}
        <span class="find-status" aria-label={model.matchPositionSpoken} data-testid="find-result">
            {model.matchPosition}
        </span>
    {:else}
        <span class="find-status" class:failure={model.readsAsFailure} data-testid={model.statusTestId}>
            {model.statusLabel}
        </span>
    {/if}
{/snippet}

{#if model.presented}
    <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
    <div
        class="find-bar"
        role="search"
        aria-label={FindLabel.findPrompt.text}
        data-testid="find-bar"
        onkeydown={(event) => model.keyDown(event)}
    >
        <!-- Typing searches; the same text written back does not. -->
        <input
            bind:this={model.field}
            class="find-field"
            placeholder={FindLabel.findPrompt.text}
            aria-label={FindLabel.findPrompt.text}
            spellcheck={false}
            autocomplete="off"
            value={model.session.query}
            oninput={(event) => model.onInput(event)}
        />
        <div class="find-reading" role="status" aria-atomic="true">{@render matchStatus()}</div>
        <button
            type="button"
            class="find-control"
            title={FindLabel.previousMatch.text}
            aria-label={FindLabel.previousMatch.text}
            disabled={!model.hasQuery}
            onclick={() => model.previous()}
        >
            <SymbolIcon name="chevron.up" size={glyphs.compactControl.size} />
        </button>
        <button
            type="button"
            class="find-control"
            title={FindLabel.nextMatch.text}
            aria-label={FindLabel.nextMatch.text}
            disabled={!model.hasQuery}
            onclick={() => model.next()}
        >
            <SymbolIcon name="chevron.down" size={glyphs.compactControl.size} />
        </button>
        <button
            type="button"
            class="find-control"
            title={FindLabel.closeFind.text}
            aria-label={FindLabel.closeFind.text}
            onclick={() => model.close()}
        >
            <SymbolIcon name="xmark" size={glyphs.menuAccessory.size} />
        </button>
    </div>
{/if}
