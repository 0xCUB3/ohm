<script lang="ts">
    import { SetupButton, SetupLabel, SetupWalkStep } from "@ohm/contracts";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { SetupImportModel } from "../SetupImportModel.svelte";

    /** The installed browsers and profiles, as the Mac's BrowserSetupBringPage presents sources. */
    let { model }: { model: SetupImportModel } = $props();
</script>

<div class="setup-page-content">
    <h2 class="setup-page-heading">{SetupWalkStep.bring.title}</h2>
    {#if model.noBrowsers}
        <p class="settings-footer" role="status">{SetupLabel.noBrowsers.text}</p>
    {/if}
    {#if model.sources.length}
        <section class="settings-group">
            <div class="settings-card setup-list">
                {#each model.sources as source (source.name)}
                    {@const chosen = model.isChosen(source)}
                    {@const status = model.status(source)}
                    <div class="setup-list-item source-row">
                        <button
                            type="button"
                            class="setup-row setup-space-row"
                            data-testid="setup-source-{source.name}"
                            disabled={model.working}
                            aria-current={chosen}
                            onclick={() => void model.choose(source)}
                        >
                            <SymbolIcon name={source.symbol} size={20} />
                            <span class="setup-space-name">{source.title}</span>
                            {#if status}<span class="settings-footer">{status}</span>{/if}
                            <SymbolIcon name="chevron.forward" size={11} class="setup-disclosure" />
                        </button>
                        {#if chosen}
                            <button
                                type="button"
                                class="setup-button secondary"
                                aria-label={SetupButton.cancel.title}
                                disabled={model.working}
                                onclick={() => void model.leaveOut(source)}
                            >
                                <SymbolIcon name="xmark" size={13} />
                            </button>
                        {/if}
                    </div>
                {/each}
            </div>
        </section>
    {/if}
    {#if !model.looked}
        <section class="settings-group">
            <button
                type="button"
                class="setup-button secondary"
                data-testid="setup-scan"
                disabled={model.searching}
                onclick={() => void model.look()}
            >
                <SymbolIcon name="magnifyingglass" size={13} />{SetupLabel.findBrowsers.text}
            </button>
        </section>
    {/if}
    {#if model.showProfiles}
        <section class="settings-group" aria-label={SetupLabel.chooseImportProfile.text}>
            <div class="settings-group-header"><h3>{SetupLabel.chooseImportProfile.text}</h3></div>
            <div class="settings-card setup-list">
                {#each model.profiles as profile (profile.id)}
                    <button
                        type="button"
                        class="setup-row setup-space-row"
                        disabled={model.working}
                        onclick={() => void model.read(profile)}
                    >
                        <span class="setup-space-name">{profile.name}</span>
                        <SymbolIcon name="chevron.forward" size={11} class="setup-disclosure" />
                    </button>
                {/each}
            </div>
        </section>
    {/if}
    {#if model.reading || model.searching}
        <p class="settings-footer" role="status">{SetupLabel.importReading.text}</p>
    {/if}
    {#if model.failure}
        <p class="setup-error" role="alert" data-testid="setup-import-error">{model.failure}</p>
        {#if model.canRetry}
            <button
                type="button"
                class="setup-button secondary"
                disabled={model.working}
                onclick={() => void model.retry()}
            >
                <SymbolIcon name="arrow.clockwise" size={13} />{SetupLabel.importRetry.text}
            </button>
        {/if}
    {/if}
</div>

<style>
    .source-row {
        display: flex;
        align-items: center;
    }

    .source-row .setup-row {
        flex: 1;
        min-width: 0;
    }
</style>
