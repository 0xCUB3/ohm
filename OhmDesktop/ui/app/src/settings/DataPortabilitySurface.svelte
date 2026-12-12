<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { Button } from "./controls";
    import type { DataPortabilityModel } from "./DataPortabilityModel.svelte";

    let { row, files }: { row: SettingsRow; files: DataPortabilityModel } = $props();
</script>

<div class="portability-actions" style:--export-slot-rows={files.reservedRows}>
    {#each files.actions as action, index (action.tag)}
        <div class="settings-row" style:grid-row={index + 1} class:concealed={files.hides(action)}>
            <Button disabled={files.isBusy || !row.isEnabled} onClick={() => void files.run(action)}>
                {action.title}
            </Button>
        </div>
    {/each}
    {#if files.exportUnavailable}
        <div class="locked-spaces">
            <div class="settings-row settings-secondary-text">{files.exportUnavailable}</div>
        </div>
    {:else if files.lockedSpaces.length}
        <div class="locked-spaces">
            <div class="settings-row settings-secondary-text">
                {files.unlockInstructions}
                {#if files.isVerifying}
                    <Button onClick={() => files.cancelUnlock()}>{files.cancelTitle}</Button>
                {/if}
            </div>
            <div class="locked-space-list">
                {#each files.lockedSpaces as space (space.id)}
                    <div class="settings-row settings-locked-row">
                        <SpaceIdentityIcon
                            symbol={space.settings.symbol}
                            branding={space.settings.look}
                            paint={space.settings.paint}
                            size={20}
                        />
                        <span class="settings-row-title settings-truncates">{space.settings.name}</span>
                        <span class="settings-spacer"></span>
                        <Button
                            classes="settings-unlock"
                            disabled={files.unlockInProgress}
                            label={files.unlockLabel(space)}
                            onClick={() => void files.unlock(space)}
                        >
                            <SymbolIcon name="lock.open.fill" size={12} />
                            {files.unlockTitle}
                        </Button>
                    </div>
                {/each}
            </div>
        </div>
    {/if}
</div>
<div class="settings-row" role="status">
    {#if files.progressMessage}
        <span class="settings-progress" aria-hidden="true"></span>
        <span class="settings-secondary-text settings-truncates">{files.progressMessage}</span>
    {:else if files.status}
        <span class="settings-actions-status" class:failed={files.status.failed} title={files.status.text}>
            <SymbolIcon name={files.status.symbol} size={12} />
            <span class="settings-truncates">{files.status.text}</span>
        </span>
    {/if}
</div>

<style>
    .portability-actions {
        display: grid;
        grid-template-columns: minmax(0, 1fr);
        grid-template-rows: calc(var(--export-slot-rows) * 49px) auto auto;
    }

    .portability-actions > .settings-row {
        grid-column: 1;
        align-self: start;
    }

    .concealed {
        visibility: hidden;
    }

    .locked-spaces {
        display: grid;
        grid-template-rows: auto minmax(0, 1fr);
        grid-area: 1 / 1;
        box-shadow: inset 0 -0.5px 0 var(--settings-hairline);
    }

    .locked-space-list {
        overflow-y: auto;
    }

    .settings-actions-status {
        min-width: 0;
    }

    .failed {
        color: var(--danger);
    }
</style>
