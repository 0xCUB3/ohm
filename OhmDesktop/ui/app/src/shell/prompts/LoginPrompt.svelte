<script lang="ts">
    import { untrack } from "svelte";

    import { Presence } from "../../animation/Presence";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { LoginPromptModel } from "./LoginPromptModel.svelte";
    import type { LoginPrompts, PageLoginPrompt } from "./LoginPrompts.svelte";

    const props: { prompts: LoginPrompts; current: PageLoginPrompt } = $props();
    const model = new LoginPromptModel(
        untrack(() => props.prompts),
        {
            get current() {
                return props.current;
            },
        },
    );
</script>

<svelte:window onkeydown={(event) => model.press(event)} />

<div
    class="ohm-popover login-prompt"
    class:anchored={model.anchored}
    role="dialog"
    aria-label={model.offer.title}
    style:left={model.position.left === undefined ? undefined : `${model.position.left}px`}
    style:top={model.position.top === undefined ? undefined : `${model.position.top}px`}
    style:visibility={model.position.visible ? undefined : "hidden"}
    style:transform-origin={model.entrance.origin}
    transition:Presence.transition|global={model.entrance}
    {@attach model.mount()}
>
    <header>
        <SymbolIcon name={model.symbol} />
        <strong>{model.offer.title}</strong>
    </header>
    <small>{model.offer.origin}</small>
    {#if model.offer.footnote}<small>{model.offer.footnote}</small>{/if}
    <div class="choices">
        {#each model.offer.choices as choice (choice.handle)}
            <button
                type="button"
                class={["sheet-button", !model.anchored && "primary"]}
                class:highlighted={model.highlights(choice.handle)}
                onclick={() => model.choose(choice.handle)}
            >
                <span>{choice.label}</span>
                {#if choice.detail}<small>{choice.detail}</small>{/if}
            </button>
        {/each}
        {#if model.showsPasswordSettings}
            <button type="button" class="sheet-button" onclick={() => props.prompts.openSettings()}>
                <SymbolIcon name="key" />Passwords…
            </button>
        {/if}
        {#if model.showsCardSettings}
            <button type="button" class="sheet-button" onclick={() => props.prompts.openPaymentCards()}>
                <SymbolIcon name={model.symbol} />{model.cardSettingsTitle}
            </button>
        {/if}
        {#if model.offer.notNow}
            <button type="button" class="sheet-button" onclick={() => model.chooseNotNow()}>
                {model.offer.notNow.label}
            </button>
        {/if}
        {#if model.offer.never}
            <button type="button" class="sheet-button" onclick={() => model.chooseNever()}>
                {model.offer.never.label}
            </button>
        {/if}
        {#if model.offer.dismissLabel}
            <button type="button" class="sheet-button" onclick={() => model.dismiss()}>
                {model.offer.dismissLabel}
            </button>
        {/if}
    </div>
</div>

<style>
    .login-prompt {
        position: absolute;
        z-index: 4;
        inset-block-start: var(--ohm-space-large);
        inset-inline-end: var(--ohm-space-large);
        display: grid;
        gap: var(--ohm-space-small);
        max-width: calc(100% - 2 * var(--ohm-space-large));
        max-height: calc(100% - 2 * var(--ohm-space-large));
        overflow: auto;
        padding: var(--ohm-space-medium);
        border-radius: var(--ohm-radius-panel);
        -webkit-app-region: initial;
    }

    .anchored {
        inset-inline-end: auto;
    }

    header,
    .choices {
        display: flex;
        gap: var(--ohm-space-small);
        align-items: center;
    }

    .anchored .choices {
        display: grid;
    }

    small {
        color: var(--prompt-ink-secondary);
        overflow-wrap: anywhere;
    }

    button {
        -webkit-app-region: no-drag;
    }

    .highlighted {
        background: var(--site-tile-hover);
    }

    button small {
        margin-inline-start: var(--ohm-space-small);
    }
</style>
