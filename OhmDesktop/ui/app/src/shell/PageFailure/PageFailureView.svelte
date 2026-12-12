<script lang="ts">
    import { DesignGlyph } from "@ohm/contracts";

    import { Presence } from "../../animation/Presence";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { PageFailureModel } from "./PageFailureModel.svelte";
    import type { PageFailureSubject } from "./PageFailureSubject";

    /**
     * What a page card shows in place of a page whose navigation failed or
     * whose engine stopped, as the Mac's `BrowserWebPageFailureOverlay` shows
     * `BrowserNavigationFailureView`. Another Space's passing card draws it
     * still.
     */
    let {
        subject,
        passive,
        element = $bindable(),
    }: {
        subject: PageFailureSubject;
        passive: boolean;
        element?: HTMLElement;
    } = $props();

    const model = new PageFailureModel({
        get subject() {
            return subject;
        },
    });
</script>

<div
    class="page-failure"
    bind:this={element}
    data-testid="navigation-failure"
    inert={passive}
    out:Presence.transition|global={model.handoffMotion(passive)}
>
    <div class="content">
        <div class="status-icon" aria-hidden="true">
            <SymbolIcon name={model.symbol} size={DesignGlyph.failureStatus.size} strokeWidth={2} />
        </div>
        <div class="headline" role="alert">
            <h1 class="title">{model.title}</h1>
            <p class="message">{model.message}</p>
            <p class="code" aria-label={model.codeLabel}>{model.code}</p>
        </div>
        <section class="card suggestions">
            <h2 class="card-title">{model.suggestionsTitle}</h2>
            {#each model.suggestions as suggestion (suggestion)}
                <p class="suggestion">
                    <SymbolIcon
                        name={PageFailureModel.suggestionSymbol}
                        size={DesignGlyph.toolbar.size}
                        class="suggestion-mark"
                    />
                    <span>{suggestion}</span>
                </p>
            {/each}
        </section>
        <div class="actions">
            <button
                type="button"
                class="action"
                aria-expanded={model.showsDetails}
                data-testid="navigation-failure-details"
                onclick={() => model.toggleDetails()}
            >
                <SymbolIcon name={model.detailsButtonSymbol} size={DesignGlyph.menu.size} strokeWidth={2} />
                {model.detailsButtonTitle}
            </button>
            {#if model.canGoBack}
                <button
                    type="button"
                    class="action"
                    title={model.backHint}
                    data-testid="navigation-failure-back"
                    onclick={() => model.goBack()}
                >
                    <SymbolIcon name="chevron.backward" size={DesignGlyph.menu.size} strokeWidth={2} />
                    {model.backTitle}
                </button>
            {/if}
            <span class="spacer"></span>
            <button
                type="button"
                class="action primary"
                title={model.retryHint}
                data-testid="navigation-failure-retry"
                onclick={() => model.retry()}
            >
                <SymbolIcon name="arrow.clockwise" size={DesignGlyph.menu.size} strokeWidth={2} />
                {model.retryTitle}
            </button>
        </div>
        {#if model.showsDetails}
            <section
                class="card details"
                data-testid="navigation-failure-technical-details"
                transition:Presence.transition={model.detailsMotion}
            >
                <h2 class="card-title">{model.detailsTitle}</h2>
                <dl>
                    {#each model.detailRows as row (row.label)}
                        <div class="detail-row">
                            <dt>{row.label}</dt>
                            <dd>{row.value}</dd>
                        </div>
                    {/each}
                </dl>
            </section>
        {/if}
    </div>
</div>

<style>
    .page-failure {
        --failure-accent: light-dark(rgb(var(--ohm-accent-light)), rgb(var(--ohm-accent-dark)));
        --failure-ink: light-dark(rgb(var(--ohm-text-display-light)), rgb(var(--ohm-text-display-dark)));
        --failure-secondary: light-dark(rgb(var(--ohm-text-secondary-light)), rgb(var(--ohm-text-secondary-dark)));
        --failure-card: light-dark(rgb(var(--ohm-surface-light)), rgb(var(--ohm-surface-dark)));
        position: absolute;
        inset: 0;
        overflow: auto;
        background: light-dark(rgb(var(--ohm-canvas-light)), rgb(var(--ohm-canvas-dark)));
        color: var(--failure-ink);
        font-family: var(--ohm-font-system);
        -webkit-app-region: no-drag;
    }

    .content {
        display: flex;
        flex-direction: column;
        gap: var(--ohm-layout-failure-gap);
        max-width: calc(var(--ohm-layout-failure-width) + var(--ohm-layout-failure-inset) * 2);
        padding: var(--ohm-layout-failure-plate) var(--ohm-layout-failure-inset);
        margin-inline: auto;
    }

    .status-icon {
        display: grid;
        place-items: center;
        width: var(--ohm-layout-failure-plate);
        height: var(--ohm-layout-failure-plate);
        border-radius: var(--ohm-space-extraLarge);
        background: color-mix(
            in srgb,
            var(--failure-accent) calc(var(--ohm-opacity-failure-plate) * 100%),
            transparent
        );
        color: var(--failure-accent);
    }

    .headline {
        display: flex;
        flex-direction: column;
        gap: var(--ohm-space-medium);
    }

    .title {
        margin: 0;
        font: var(--ohm-type-display-failure);
    }

    .message {
        margin: 0;
        font: var(--ohm-type-body);
        color: var(--failure-secondary);
    }

    .code {
        margin: 0;
        font: var(--ohm-type-note);
        font-family: var(--ohm-font-mono);
        color: var(--failure-secondary);
        user-select: text;
    }

    .card {
        display: flex;
        flex-direction: column;
        gap: var(--ohm-space-medium);
        padding: var(--ohm-layout-failure-card-inset);
        border-radius: var(--ohm-radius-card);
        background: var(--failure-card);
    }

    .card-title {
        margin: 0;
        font: var(--ohm-type-label);
    }

    .suggestion {
        display: flex;
        align-items: flex-start;
        gap: var(--ohm-space-small);
        margin: 0;
        font: var(--ohm-type-body);
    }

    .suggestion :global(.suggestion-mark) {
        flex: none;
        margin-top: var(--ohm-layout-hairline);
        color: var(--failure-accent);
    }

    .actions {
        display: flex;
        flex-wrap: wrap;
        align-items: center;
        gap: var(--ohm-space-medium);
    }

    .spacer {
        flex: 1 1 auto;
        min-width: var(--ohm-space-extraExtraLarge);
    }

    .action {
        display: inline-flex;
        align-items: center;
        gap: var(--ohm-space-small);
        min-height: var(--ohm-space-section);
        padding: var(--ohm-space-extraSmall) var(--ohm-space-large);
        border-radius: var(--ohm-radius-control);
        background: var(--failure-card);
        color: var(--failure-ink);
        font: var(--ohm-type-control-title);
    }

    .action:hover {
        background: color-mix(in srgb, var(--failure-card), currentColor calc(var(--ohm-opacity-hover) * 100%));
    }

    .action:active {
        background: color-mix(in srgb, var(--failure-card), currentColor calc(var(--ohm-opacity-selection) * 100%));
    }

    .action.primary {
        --failure-card: light-dark(rgb(var(--ohm-action-light)), rgb(var(--ohm-action-dark)));
        color: var(--ohm-paper);
    }

    .action:focus-visible {
        outline: var(--ohm-layout-focus-ring) solid var(--failure-accent);
        outline-offset: var(--ohm-layout-hairline);
    }

    dl {
        display: flex;
        flex-direction: column;
        gap: var(--ohm-space-small);
        margin: 0;
        user-select: text;
    }

    .detail-row {
        display: flex;
        justify-content: space-between;
        gap: var(--ohm-space-medium);
    }

    dt {
        font: var(--ohm-type-note);
        color: var(--failure-secondary);
    }

    dd {
        margin: 0;
        font: var(--ohm-type-note);
        font-family: var(--ohm-font-mono);
        text-align: end;
        overflow-wrap: anywhere;
    }

    @media (forced-colors: active) {
        .card,
        .action {
            border: var(--ohm-layout-hairline) solid ButtonText;
        }

        .action:focus-visible {
            outline-color: Highlight;
        }
    }
</style>
