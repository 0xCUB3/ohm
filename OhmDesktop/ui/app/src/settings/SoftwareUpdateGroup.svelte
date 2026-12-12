<script lang="ts">
    import { SettingsItem, UpdateCommand, UpdateLabel } from "@ohm/contracts";

    import type { ReleasePages } from "../updates/ReleasePages";
    import { SoftwareUpdates } from "../updates/SoftwareUpdates.svelte";
    import { UpdateCommands } from "../updates/UpdateCommands";
    import { UpdatePhase } from "../updates/UpdatePhase";
    import { Button, Picker, Row, Toggle } from "./controls";

    let { releasePages }: { releasePages: ReleasePages } = $props();

    /**
     * BrowserSoftwareUpdateSettingsSection's rows, as Windows offers them under
     * About: SoftwareUpdates' automatic checks and channel, and the section's
     * own Check for Updates… while no step shows, or where an update stands and
     * what it offers, each step's words and commands as the core's UpdateStep
     * gives them. A copy of Ohm that wasn't installed has no updates to follow.
     */
    const updates = SoftwareUpdates.shared;
    const commands = new UpdateCommands(updates);
    const phase = $derived(updates.phase);
</script>

<Toggle
    title={UpdateLabel.checksAutomatically.text}
    checked={updates.checksAutomatically}
    disabled={!updates.isEnabled}
    onChange={(checks) => updates.setChecksAutomatically(checks)}
/>
{#if updates.offersChoice}
    <Picker
        title={UpdateLabel.channel.text}
        value={updates.channel}
        disabled={!updates.isEnabled}
        choices={updates.channelChoices}
        onChange={(channel) => void updates.setChannel(channel)}
    />
{/if}
{#if !phase.step.showsStatus}
    <div class="settings-row settings-update-actions">
        <Button disabled={!updates.isEnabled} onClick={() => commands.perform(UpdateCommand.check)}>
            {UpdateCommand.check.title}
        </Button>
    </div>
{:else}
    <Row title={phase.step.title} subtitle={phase.detail ?? undefined}>
        {#if releasePages.hasOfferedRelease}
            <button
                type="button"
                class="settings-link-button"
                aria-label={UpdateLabel.openUpdateReleaseNotes.text}
                onclick={() => void releasePages.openOffered()}
            >
                {SettingsItem.releaseNotes.title}
            </button>
        {/if}
        {#if phase.showsActivity}
            <span class="settings-progress" role="progressbar" aria-label={UpdateLabel.progress.text}></span>
        {/if}
        {#if phase.progress !== null}
            <progress
                class="settings-update-progress"
                aria-label={UpdateLabel.progress.text}
                max={UpdatePhase.progressMaximum}
                value={phase.progress}
            ></progress>
        {/if}
        {#each phase.step.offers as command (command.tag)}
            <Button onClick={() => commands.perform(command)}>{command.title}</Button>
        {/each}
    </Row>
{/if}
