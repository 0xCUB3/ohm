<script lang="ts">
    import { untrack } from "svelte";

    import { ExtensionSettingsLabel, type InstalledExtension } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { Switch } from "./controls";
    import { ExtensionSettingsRow } from "./ExtensionSettingsRow.svelte";
    import type { ExtensionTabModel } from "./ExtensionTabModel.svelte";

    /** The disclosure and switch for one installed extension, as in BrowserExtensionRow. */
    let { tab, item }: { tab: ExtensionTabModel; item: InstalledExtension } = $props();
    const row = new ExtensionSettingsRow(
        untrack(() => tab),
        {
            get item() {
                return item;
            },
        },
    );
</script>

<div class="settings-extension">
    <div class="settings-row">
        <button
            type="button"
            class="settings-disclosure"
            aria-expanded={row.open}
            aria-label={item.name}
            onclick={() => row.disclose()}
        >
            <SymbolIcon name={row.open ? "chevron.down" : "chevron.right"} size={10} />
        </button>
        <span class="settings-extension-icon">
            {#if row.icon}<img src={row.icon} alt="" />{:else}<SymbolIcon name="puzzlepiece.extension" size={16} />{/if}
        </span>
        <div class="settings-row-text">
            <span class="settings-row-title">
                <span class="settings-truncates">{item.name}</span>
                <span class="settings-extension-version">{item.version}</span>
            </span>
            {#if item.description}<span class="settings-row-subtitle settings-clamps">{item.description}</span>{/if}
            {#if item.fromWebStore}
                <span class="settings-row-subtitle settings-extension-source">
                    {ExtensionSettingsLabel.storeSource.text}
                </span>
            {/if}
        </div>
        <Switch
            label={row.enabledLabel}
            checked={item.enabled}
            disabled={!item.changeable}
            onChange={(on) => row.setEnabled(on)}
        />
    </div>
    {#if row.open}
        <div class="settings-extension-details">
            {#if item.fromWebStore}
                <button type="button" class="settings-link-button" onclick={() => row.copy()}>
                    {ExtensionSettingsLabel.copy.text}
                </button>
            {/if}
            {#if item.permissions.length > 0}
                <div class="settings-extension-permissions">
                    <strong>{ExtensionSettingsLabel.permissions.text}</strong>
                    {#each item.permissions as permission (permission)}<span>{permission}</span>{/each}
                </div>
            {/if}
            <button type="button" class="settings-link-button" onclick={() => row.manage()}>
                <SymbolIcon name="hand.raised" size={12} />
                {ExtensionSettingsLabel.managePermissions.text}
            </button>
            {#if row.showsOptions}
                <button type="button" class="settings-link-button" onclick={() => row.options()}>
                    <SymbolIcon name="gearshape" size={12} />
                    {ExtensionSettingsLabel.options.text}
                </button>
            {/if}
            {#if item.changeable}
                <button type="button" class="settings-link-button destructive" onclick={() => row.remove()}>
                    <SymbolIcon name="trash" size={12} />
                    {ExtensionSettingsLabel.remove.text}
                </button>
            {/if}
        </div>
    {/if}
</div>

<style>
    .settings-row-text {
        grid-template-columns: minmax(0, 1fr);
    }
</style>
