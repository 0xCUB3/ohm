<script lang="ts">
    import type { SearchProvider } from "@ohm/contracts";
    import { motion } from "@ohm/design";

    import { Presence } from "../animation/Presence";
    import { Timed } from "../animation/Timed";
    import { ProviderIcon } from "../palette/CommandPalette";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { Button, Picker, Row, Switch, Toggle } from "./controls";
    import type { SearchProviderList } from "./SearchProviderList.svelte";

    /**
     * One search provider, as the Mac's BrowserSearchProviderRow: closed to its icon, name, main shortcut and
     * the switch that offers a built-in to Tab; opened, each of a built-in's options drawn as it describes
     * itself, then the buttons that edit it and remove one the person added.
     */
    let { providers, provider }: { providers: SearchProviderList; provider: SearchProvider } = $props();

    const expanded = $derived(providers.isExpanded(provider));
    const disclosure = $derived(Timed.reducesMotion() ? { duration: 0 } : motion.disclosure);
</script>

<div class="settings-row settings-provider" data-testid="search-provider-{provider.name}">
    <button
        type="button"
        class="settings-provider-summary"
        aria-expanded={expanded}
        onclick={() => providers.toggle(provider)}
    >
        <span class="settings-disclosure" class:expanded style:transition={Timed.transitionStyle("rotate", disclosure)}>
            <SymbolIcon name="chevron.right" size={10} />
        </span>
        <ProviderIcon {provider} size={20} />
        <span class="settings-row-title">{provider.title}</span>
        {#if provider.shortcuts[0]}<span class="settings-provider-shortcut">{provider.shortcuts[0]}</span>{/if}
    </button>
    {#if provider.builtIn}
        {@const builtIn = provider.builtIn}
        <Switch
            label={provider.title}
            checked={providers.isEnabled(provider)}
            disabled={providers.isDefault(provider)}
            onChange={(isEnabled) => providers.setEnabled(builtIn, isEnabled)}
        />
    {/if}
</div>
{#if expanded}
    <div transition:Presence.transition={{ pose: { opacity: 0 }, timing: disclosure }}>
        {#if provider.builtIn}
            {@const builtIn = provider.builtIn}
            {#each builtIn.options as option (option.name)}
                <div class="settings-provider-option" data-testid="search-option-{option.name}">
                    {#if option.isSwitch}
                        <Toggle
                            title={option.title}
                            checked={providers.isOn(option, builtIn)}
                            onChange={(isOn) => providers.setSwitch(option, builtIn, isOn)}
                        />
                    {:else if option.acceptsText}
                        <Row title={option.title}>
                            <span class="settings-text-field">
                                <input
                                    aria-label={option.title}
                                    placeholder={option.textExample ?? undefined}
                                    value={providers.valueOf(option, builtIn) ?? ""}
                                    onchange={(event) =>
                                        providers.commitText(option, builtIn, event.currentTarget.value)}
                                />
                            </span>
                        </Row>
                    {:else}
                        <Picker
                            title={option.title}
                            value={providers.valueOf(option, builtIn)}
                            choices={providers.choicesOf(option)}
                            onChange={(value) => providers.setOption(option, builtIn, value)}
                        />
                    {/if}
                </div>
            {/each}
        {/if}
        <div class="settings-row settings-provider-option">
            <div class="settings-row-control">
                <Button onClick={() => providers.edit(provider)}>{providers.editTitle(provider)}</Button>
                {#if provider.customId}
                    {@const customId = provider.customId}
                    <Button destructive onClick={() => providers.remove(customId)}>{providers.removeTitle}</Button>
                {/if}
            </div>
        </div>
    </div>
{/if}

<style>
    .settings-disclosure.expanded {
        rotate: 90deg;
    }

    .settings-provider-summary {
        display: flex;
        flex: 1;
        align-items: center;
        gap: 8px;
        min-width: 0;
        padding: 0;
        border: 0;
        background: transparent;
        color: inherit;
        font: inherit;
        text-align: start;
    }

    .settings-provider-summary .settings-row-title {
        flex: 1;
    }

    .settings-provider-shortcut {
        font-family: ui-monospace, monospace;
        font-size: 12px;
        color: var(--settings-secondary);
    }

    .settings-provider-option {
        padding-inline-start: 46px;
        box-shadow: inset 0 0.5px 0 var(--settings-hairline);
    }

    .settings-provider-option :global(.settings-row) {
        padding-inline-start: 0;
    }
</style>
