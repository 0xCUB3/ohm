<script lang="ts">
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { WaitingPermission } from "../prompts/WaitingPermission";

    /**
     * A site's permission request waiting under Site Controls' header, as the
     * Mac's `SiteControlsWaitingItem` draws one (lines 105-142): what the site
     * asks beside the core's symbol, the site and the site it asks from inside,
     * Deny and Allow named in full for assistive technologies, and the switch
     * that remembers the answer in the Space. Nothing in it is the default, so
     * no key grants it.
     */
    let { waiting }: { waiting: WaitingPermission } = $props();
</script>

<div class="site-permission-request" role="group" aria-label={waiting.title} data-prompt-id={waiting.promptId}>
    <div class="site-permission-row">
        <div class="site-permission-copy">
            <SymbolIcon name={waiting.symbol} role={glyphs.row} />
            <span class="site-permission-words">
                <span class="site-permission-title">{waiting.title}</span>
                {#each waiting.details as detail, index (index)}
                    <span class="site-permission-detail">{detail}</span>
                {/each}
            </span>
        </div>
        <div class="site-permission-actions">
            {#each waiting.buttons as button, index (index)}
                <button
                    type="button"
                    class={["setup-button", "site-permission-answer", button.isProminent && "primary"]}
                    aria-label={button.accessibilityTitle ?? undefined}
                    onpointerdown={(event) => waiting.beginPress(event)}
                    onpointerup={(event) => waiting.finishPress(event, button)}
                    onpointercancel={() => waiting.cancelPress()}
                    onclick={(event) => waiting.activate(event, button)}
                >
                    {button.title}
                </button>
            {/each}
        </div>
    </div>
    <label class="site-permission-remember">
        <input type="checkbox" role="switch" bind:checked={waiting.choice.remembers} />
        {waiting.rememberLabel}
    </label>
</div>

<style>
    .site-permission-request {
        display: flex;
        flex-direction: column;
        gap: 5px;
        padding: 7px var(--ohm-space-small) 7px 10px;
        border-radius: var(--ohm-radius-control);
        background: color-mix(in srgb, var(--prompt-ink) 7%, transparent);
        font: var(--ohm-type-note);
    }

    .site-permission-row {
        display: flex;
        flex-wrap: wrap;
        align-items: center;
        gap: 5px calc(var(--ohm-space-small) + 1px);
        color: var(--prompt-ink-secondary);
    }

    .site-permission-copy {
        display: grid;
        grid-template-columns: 13px minmax(0, 1fr);
        align-items: start;
        gap: calc(var(--ohm-space-small) + 1px);
        flex: 1 0 max-content;
        max-width: 100%;
    }

    .site-permission-words {
        display: flex;
        flex-direction: column;
        gap: 1px;
        overflow-wrap: anywhere;
    }

    .site-permission-title {
        color: var(--prompt-ink);
        font-weight: 600;
    }

    .site-permission-actions {
        display: flex;
        flex: none;
        gap: calc(var(--ohm-space-small) + 1px);
        margin-inline-start: auto;
    }

    .site-permission-remember {
        display: flex;
        align-items: center;
        gap: 6px;
        padding-left: calc(17px + var(--ohm-space-small) + 1px);
    }
</style>
