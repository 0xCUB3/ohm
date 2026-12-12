<script lang="ts">
    import { untrack } from "svelte";

    import { ExtensionSettingsLabel, type SettingsRow, type SpaceState } from "@ohm/contracts";

    import type { Session } from "../Session";
    import { Button, Group, Row } from "./controls";
    import ExtensionCopySheet from "./ExtensionCopySheet.svelte";
    import ExtensionRow from "./ExtensionRow.svelte";
    import { ExtensionTabModel } from "./ExtensionTabModel.svelte";

    /** The live registry surface of a Space's Extensions tab. */
    let { session, space, row }: { session: Session; space: SpaceState; row: SettingsRow } = $props();
    const tab = new ExtensionTabModel(
        untrack(() => session),
        untrack(() => space),
    );
</script>

{#if row.isEnabled && !tab.refusal}
    <Group title={ExtensionSettingsLabel.add.text}>
        <div class="settings-row settings-buttons-row">
            <Button onClick={() => tab.openStore()}>{ExtensionSettingsLabel.store.text}</Button>
            <Button onClick={() => tab.openManager()}>{ExtensionSettingsLabel.manager.text}</Button>
            <span class="settings-spacer"></span>
            <Button onClick={() => tab.openShortcuts()}>{ExtensionSettingsLabel.shortcuts.text}</Button>
        </div>
    </Group>
{/if}
<Group title={ExtensionSettingsLabel.installed.text}>
    {#if tab.refusal}
        <Row>{#snippet title()}<span class="settings-secondary-text">{tab.refusal}</span>{/snippet}</Row>
    {:else}
        {#each tab.installed as item (item.id)}
            <ExtensionRow {tab} {item} />
        {:else}
            <Row>
                {#snippet title()}<span class="settings-secondary-text">
                        {ExtensionSettingsLabel.empty.text}
                    </span>{/snippet}
            </Row>
        {/each}
    {/if}
</Group>
{#if tab.sharing}<p class="settings-footer">{tab.sharing}</p>{/if}
{#if tab.copying}
    <ExtensionCopySheet {tab} item={tab.copying} />
{/if}
