<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import { Button, Group } from "./controls";
    import SearchProviderEditor from "./SearchProviderEditor.svelte";
    import { SearchProviderList } from "./SearchProviderList.svelte";
    import SearchProviderRow from "./SearchProviderRow.svelte";

    /**
     * Every search provider the device offers (`SettingsSurface.searchProviders`), as the Mac's
     * BrowserSearchProvidersSettingsSection draws them: a group for each kind, then Add Provider… and
     * Restore Defaults…, and the editor sheet over them while a provider is edited.
     */
    let { providers }: { row: SettingsRow; providers: SearchProviderList } = $props();
</script>

{#each SearchProviderList.kinds as kind (kind.name)}
    <Group title={kind.title}>
        {#each providers.of(kind) as provider (provider.name)}
            <SearchProviderRow {providers} {provider} />
        {/each}
    </Group>
{/each}
<Group>
    <div class="settings-row">
        <div class="settings-row-control">
            <Button onClick={() => providers.add()}>{providers.addTitle}</Button>
            <Button onClick={() => providers.askToRestore()}>{providers.restoreTitle}</Button>
        </div>
    </div>
</Group>
{#if providers.editing}
    <SearchProviderEditor {providers} draft={providers.editing} />
{/if}
