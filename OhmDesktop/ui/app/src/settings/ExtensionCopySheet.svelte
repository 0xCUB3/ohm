<script lang="ts">
    import { untrack } from "svelte";

    import { ExtensionCopyLabel, type InstalledExtension, PromptLabel } from "@ohm/contracts";

    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import { Button } from "./controls";
    import { ExtensionCopyModel } from "./ExtensionCopyModel.svelte";
    import type { ExtensionTabModel } from "./ExtensionTabModel.svelte";

    /** A multi-selection sheet for reviewing an extension package in other Spaces. */
    let { tab, item }: { tab: ExtensionTabModel; item: InstalledExtension } = $props();
    const copy = new ExtensionCopyModel(
        untrack(() => tab),
        untrack(() => item),
    );
    let dialog: HTMLDialogElement;
</script>

<dialog
    bind:this={dialog}
    class="sheet extension-review extension-copy"
    aria-label={ExtensionCopyLabel.title.text}
    onclose={() => copy.dismiss()}
    {@attach copy.show()}
>
    <div class="sheet-body">
        <h2 class="sheet-title">{ExtensionCopyLabel.title.text}</h2>
        <strong>{item.name}</strong>
        <p class="sheet-message">{ExtensionCopyLabel.dataNote.text}</p>
        {#if copy.refusal}
            <p class="sheet-message">{copy.refusal}</p>
        {/if}
        {#if copy.isReady}
            {#if copy.destinations.length === 0}
                <p class="sheet-message">{ExtensionCopyLabel.unavailable.text}</p>
            {:else}
                <div class="extension-other-spaces">
                    <span>{copy.count}</span>
                    <span class="settings-spacer"></span>
                    <Button onClick={() => copy.toggleAll()}>
                        {copy.allSelected ? ExtensionCopyLabel.deselectAll.text : ExtensionCopyLabel.selectAll.text}
                    </Button>
                </div>
                <div class="extension-spaces">
                    {#each copy.destinations as space (space.id)}
                        <label class="extension-space">
                            <input
                                type="checkbox"
                                checked={copy.includes(space.id)}
                                onchange={() => copy.toggle(space.id)}
                            />
                            <SpaceIdentityIcon
                                symbol={space.settings.symbol}
                                branding={space.settings.look}
                                paint={space.settings.paint}
                                size={24}
                            />
                            {space.settings.name}
                        </label>
                    {/each}
                </div>
            {/if}
        {/if}
    </div>
    <div class="sheet-actions">
        <Button classes="sheet-button" onClick={() => copy.dismiss(dialog)}>{PromptLabel.cancel.text}</Button>
        <Button classes="sheet-button primary" disabled={!copy.canReview} onClick={() => void copy.review(dialog)}>
            {ExtensionCopyLabel.review.text}
        </Button>
    </div>
</dialog>

<style>
    .extension-copy {
        --prompt-surface: var(--settings-card);
        --prompt-ink: var(--settings-ink);
        --prompt-ink-secondary: var(--settings-secondary);
        --alert-ink: var(--settings-ink);
        --alert-button: var(--settings-hairline);
        border: 0;
        padding: 0;
        background: var(--prompt-surface);
        color: var(--prompt-ink);
        -webkit-app-region: initial;
    }

    .extension-copy .sheet-message {
        color: var(--prompt-ink-secondary);
    }

    .extension-copy::backdrop {
        background: rgb(0 0 0 / 0.55);
    }

    .extension-spaces {
        max-height: min(280px, 30vh);
        overflow: auto;
    }
</style>
