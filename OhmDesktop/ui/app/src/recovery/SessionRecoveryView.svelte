<script lang="ts">
    import { DesignGlyph } from "@ohm/contracts";

    import Sheet from "../shell/prompts/PromptSheet/Sheet.svelte";
    import TitleBar from "../shell/TitleBar.svelte";
    import SymbolIcon from "../SymbolIcon.svelte";
    import type { SessionRecoveryModel } from "./SessionRecoveryModel.svelte";

    /**
     * What a launch whose core couldn't open its session shows, as the Mac's
     * `BrowserSessionRecoveryView` (`SessionRecoveryModel`), under the
     * window's own title bar.
     */
    let { recovery }: { recovery: SessionRecoveryModel } = $props();
    let restoreButton: HTMLButtonElement | undefined = $state();
</script>

<div class="session-recovery" data-testid="session-recovery">
    <TitleBar shell={recovery.shell} />
    <main class="content" inert={recovery.confirmsRestore}>
        <h1 class="title">
            <SymbolIcon
                name="externaldrive.badge.exclamationmark"
                size={DesignGlyph.paletteFavicon.size}
                strokeWidth={2}
            />
            <span>{recovery.title}</span>
        </h1>
        <p>{recovery.message}</p>
        <p>{recovery.recoveryNote}</p>
        {#if recovery.offersRestore}
            <button
                type="button"
                class="recovery-button"
                disabled={recovery.working}
                bind:this={restoreButton}
                data-testid="session-recovery-restore"
                onclick={() => recovery.askToRestore()}
            >
                {recovery.restoreTitle}
            </button>
        {/if}
        {#if recovery.recoveryError}
            <p class="error">{recovery.recoveryError}</p>
        {/if}
        <button
            type="button"
            class="recovery-button prominent"
            disabled={recovery.working}
            data-testid="session-recovery-retry"
            onclick={() => recovery.retry()}
        >
            {recovery.retryTitle}
        </button>
        <button type="button" class="recovery-button" onclick={() => recovery.showSavedFiles()}>
            {recovery.showFilesTitle}
        </button>
    </main>
    {#if recovery.confirmsRestore}
        <div class="confirmation">
            <Sheet
                title={recovery.confirmTitle}
                primary={recovery.restoreTitle}
                secondary={recovery.cancelTitle}
                focusSecondary
                invoker={restoreButton}
                onPrimary={() => void recovery.restore()}
                onSecondary={() => recovery.cancelRestore()}
                onEscape={() => recovery.cancelRestore()}
            >
                <p class="sheet-message">{recovery.confirmMessage}</p>
            </Sheet>
        </div>
    {/if}
</div>

<style>
    .session-recovery {
        position: relative;
        height: 100%;
        display: flex;
        flex-direction: column;
        background: light-dark(rgb(var(--ohm-canvas-light)), rgb(var(--ohm-canvas-dark)));
        color: light-dark(rgb(var(--ohm-text-display-light)), rgb(var(--ohm-text-display-dark)));
        font: var(--ohm-type-body);
    }

    .content {
        display: flex;
        flex-direction: column;
        align-items: flex-start;
        gap: var(--ohm-space-extraLarge);
        width: min(calc(var(--ohm-layout-session-recovery-width) + var(--ohm-space-section) * 2), 100%);
        box-sizing: border-box;
        margin: 0 auto;
        padding: var(--ohm-space-section);
        overflow: auto;
        -webkit-app-region: no-drag;
    }

    .title {
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
        margin: 0;
        font: var(--ohm-type-lead);
    }

    p {
        margin: 0;
    }

    .error {
        color: light-dark(rgb(var(--ohm-danger-light)), rgb(var(--ohm-danger-dark)));
    }

    .recovery-button {
        min-height: var(--ohm-menu-row-height);
        padding-inline: var(--ohm-space-medium);
        border-radius: var(--ohm-radius-compact);
        background: color-mix(in srgb, currentColor calc(var(--ohm-opacity-chrome-surface) * 100%), transparent);
        color: inherit;
        font: inherit;
    }

    .recovery-button.prominent {
        background: light-dark(rgb(var(--ohm-action-light)), rgb(var(--ohm-action-dark)));
        color: var(--ohm-paper);
    }

    .recovery-button:hover:not(:disabled) {
        box-shadow: inset 0 0 0 var(--ohm-layout-hairline) var(--ohm-divider);
    }

    .recovery-button:active:not(:disabled) {
        box-shadow: inset 0 0 0 var(--ohm-layout-focus-ring) var(--ohm-divider);
    }

    .recovery-button:disabled {
        opacity: var(--ohm-opacity-disabled-control);
    }

    .confirmation {
        position: absolute;
        inset: 0;
        display: grid;
        place-items: center;
        -webkit-app-region: no-drag;
    }

    @media (forced-colors: active) {
        .recovery-button {
            border: var(--ohm-layout-hairline) solid ButtonText;
        }
    }
</style>
