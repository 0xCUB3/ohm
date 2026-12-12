<script lang="ts">
    import type { SettingsPageSection } from "@ohm/contracts";

    import { Group } from "./controls";
    import { SettingsGroupModel } from "./SettingsGroupModel";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";

    /** One group of a page the core describes: its heading with its Reset, its rows on one card, and the note under it. */
    let { section, page }: { section: SettingsPageSection; page: SettingsPageModel } = $props();

    const group = $derived(new SettingsGroupModel(section, page));
</script>

{#snippet reset()}
    <button
        type="button"
        class={["settings-group-reset", "settings-group-reset-slot", group.showsReset && "shown"]}
        style:transition={group.fade}
        aria-label={group.resetName}
        inert={!group.showsReset}
        onclick={() => group.reset()}
    >
        {group.resetTitle}
    </button>
{/snippet}

{#if group.isNoteOnly}
    <section class="settings-group"><p class="settings-footer">{group.footer}</p></section>
{:else}
    {#if group.isFramed}
        <Group
            title={group.title}
            footer={group.footer}
            disabled={group.isDisabled}
            trailing={group.keepsResetPlace ? reset : undefined}
        >
            {#each group.rows as entry (entry.row.item.tag)}
                <entry.view.component row={entry.row} {...entry.view.props} />
            {/each}
        </Group>
    {:else}
        {#each group.rows as entry (entry.row.item.tag)}
            <entry.view.component row={entry.row} {...entry.view.props} />
        {/each}
    {/if}
{/if}
