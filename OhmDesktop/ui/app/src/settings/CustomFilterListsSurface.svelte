<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow } from "@ohm/contracts";

    import type { Session } from "../Session";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { Button, Switch } from "./controls";
    import { CustomFilterListsModel } from "./CustomFilterListsModel.svelte";

    /** Subscribed custom filter lists and the address field that adds another (`SettingsSurface.customFilterLists`). */
    let { row, session }: { row: SettingsRow; session: Session } = $props();

    const customLists = new CustomFilterListsModel(untrack(() => session));
</script>

{#each customLists.lists as state (state.list.id)}
    {@const note = customLists.noteFor(state)}
    <div class="settings-row">
        <div class="settings-row-text">
            <span class="settings-row-title settings-truncates">{state.title}</span>
            {#if state.list.url}<span class="settings-row-subtitle settings-truncates-middle" title={state.list.url}>{state.list.url}</span>{/if}
            {#if note}<span class="settings-row-subtitle">{note}</span>{/if}
        </div>
        <div class="settings-row-control">
            <Switch
                label={state.title}
                checked={state.list.isOn}
                disabled={!row.isEnabled}
                onChange={() => customLists.toggle(state)}
            />
            <button
                type="button"
                class="settings-icon-button"
                disabled={!row.isEnabled}
                aria-label={customLists.removeLabel(state)}
                title={customLists.removeLabel(state)}
                onclick={() => customLists.remove(state)}
            >
                <SymbolIcon name="minus.circle" size={15} />
            </button>
        </div>
    </div>
{/each}
<div class="settings-row">
    <span class="settings-text-field">
        <input
            value={customLists.address}
            placeholder={customLists.placeholder}
            aria-label={customLists.addressLabel}
            disabled={!row.isEnabled}
            spellcheck={false}
            autocapitalize="off"
            autocorrect="off"
            inputmode="url"
            oninput={(event) => customLists.setAddress(event.currentTarget.value)}
            onkeydown={(event) => customLists.onKeyDown(event)}
        />
    </span>
    <Button disabled={!row.isEnabled || !customLists.canAdd} onClick={() => void customLists.add()}>
        {customLists.addTitle}
    </Button>
</div>
{#if customLists.addError}
    <div class="settings-row"><span class="settings-actions-status">{customLists.addError}</span></div>
{/if}
